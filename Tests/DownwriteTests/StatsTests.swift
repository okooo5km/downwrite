import XCTest
import AppKit
@testable import Downwrite
@testable import DownwriteCore

/// The status pill's word count (`EditorStats.swift`): counted at once when a document opens or reloads, once after typing pauses
/// (never on the key path), off the main thread, and a count that an edit overtook is never shown. okooo5km(十里)
@MainActor
final class StatsTests: XCTestCase {
    /// Counts the calls of the count seam (it runs on a background queue).
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
        func add() { lock.lock(); n += 1; lock.unlock() }
    }

    private func spin(timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        return condition()
    }

    private func spin(for seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
    }

    private func make(_ text: String, calls: Calls) -> (EditorHarness, DocumentStatsModel) {
        let h = EditorHarness(text: text)
        closeWhenDone(h)
        h.coordinator.statsCount = { calls.add(); return EditorCoordinator.countStats($0) }
        let model = DocumentStatsModel()
        h.coordinator.statsModel = model
        return (h, model)
    }

    func testOpeningCountsAtOnce() {
        let calls = Calls()
        let text = longPlainDocument(paragraphs: 40)
        let model = DocumentStatsModel()
        let h = EditorHarness(text: text, stats: model)            // (the model is there before the editor attaches, as in the app)
        closeWhenDone(h)
        h.coordinator.statsCount = { calls.add(); return EditorCoordinator.countStats($0) }   // (before the run loop turns)
        XCTAssertTrue(spin(timeout: 1) { model.stats != nil }, "the pill has its numbers without a key being typed")
        XCTAssertEqual(model.stats, DocumentStats(text))
        XCTAssertEqual(calls.value, 1)
    }

    func testTypingCountsOnceAfterThePauseAndShowsTheExactCount() {
        let calls = Calls()
        let (h, model) = make(longPlainDocument(paragraphs: 300), calls: calls)
        XCTAssertTrue(spin { model.stats != nil })
        XCTAssertEqual(calls.value, 1)
        h.coordinator.statsDelay = 0.2
        h.placeCaret(at: h.index(of: "river"))
        for c in "a few more words typed here, quickly " {        // (37 keys, 20 ms apart: always inside the pause)
            h.type(String(c))
            spin(for: 0.02)
            XCTAssertEqual(calls.value, 1, "no count while typing")
        }
        XCTAssertTrue(spin { calls.value == 2 && model.stats == DocumentStats(h.textView.string) }, "one count once typing paused")
        spin(for: 0.3)
        XCTAssertEqual(calls.value, 2, "and only one")
        XCTAssertEqual(model.stats, DocumentStats(h.textView.string))
        XCTAssertEqual(model.stats?.words, DocumentStats(longPlainDocument(paragraphs: 300)).words + 7)
    }

    func testACountThatAnEditOvertookIsNeverShown() {
        let release = DispatchSemaphore(value: 0)
        let first = Calls()
        let h = EditorHarness(text: "one two three")
        closeWhenDone(h)
        h.coordinator.statsDelay = 0.05
        h.coordinator.statsCount = { text in
            first.add()
            if first.value == 1 { release.wait() }               // (the opening count waits until the test has typed)
            return EditorCoordinator.countStats(text)
        }
        let model = DocumentStatsModel()
        h.coordinator.statsModel = model
        XCTAssertTrue(spin { first.value == 1 })
        h.select(13)
        h.type(" four")
        release.signal()
        XCTAssertTrue(spin { model.stats != nil })
        XCTAssertEqual(model.stats?.words, 4, "the stale count of three words was dropped, not shown")
    }

    func testAReloadFromDiskCountsAtOnce() {
        let calls = Calls()
        let (h, model) = make("one two", calls: calls)
        XCTAssertTrue(spin { model.stats?.words == 2 })
        h.coordinator.statsDelay = 10                                    // (typing would wait; a reload must not)
        h.coordinator.update(text: "one two three four five", settings: h.coordinator.settings!)
        XCTAssertTrue(spin(timeout: 1) { model.stats?.words == 5 })
    }
}

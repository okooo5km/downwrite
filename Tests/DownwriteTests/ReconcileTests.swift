import XCTest
import AppKit
@testable import Downwrite
@testable import DownwriteCore

/// The safety net under the incremental analysis (EditorReconcile.swift): once typing pauses after an incremental analysis, a full one
/// runs off the main thread; a difference is adopted and counted, an equal result changes nothing, a key typed meanwhile discards it,
/// and with the switch off it never runs. okooo5km(十里)
@MainActor
final class ReconcileTests: XCTestCase {
    private let doc = "# Title\n\nSome **bold** text, a party :tada: here.\n\nAnother paragraph with *it*.\n\nThird one.\n\nFourth.\n"

    private func make(on: Bool = true) -> EditorHarness {
        let h = EditorHarness(text: doc)
        closeWhenDone(h)
        h.coordinator.incrementalAnalysisEnabled = on
        h.coordinator.analysisState = nil                    // (the switch is on by default: start every case from "no state yet")
        h.coordinator.reconcileDelay = 0.05
        h.coordinator.onReconcileMismatch = { kinds in XCTFail("unexpected difference: \(kinds)") }
        h.select(h.index(of: "Fourth") + 6)
        return h
    }

    @discardableResult
    private func spin(timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        return condition()
    }

    private func spin(for seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    }

    func testAWrongIncrementalResultIsPutRightWhenTypingPauses() {
        let h = make()
        let c = h.coordinator
        h.type("x")                                         // (no state yet: a full analysis)
        XCTAssertEqual(c.incrementalAnalyses, 0)
        var reported: [[String]] = []
        c.onReconcileMismatch = { reported.append($0) }
        c.corruptIncrementalAnalysis = { a in a.emoji = [] }
        h.type("y")
        c.corruptIncrementalAnalysis = nil
        XCTAssertEqual(c.incrementalAnalyses, 1)
        XCTAssertNil(h.attrs(at: h.index(of: ":tada:"))[.dwEmoji], "the corrupted analysis is what the editor shows")
        XCTAssertTrue(spin { c.reconciliations == 1 })
        XCTAssertEqual(c.reconcileMismatches, 1)
        XCTAssertEqual(reported, [["emoji"]])
        XCTAssertEqual(c.analysis, MarkdownAnalyzer.analyze(h.textView.string))
        XCTAssertNotNil(h.attrs(at: h.index(of: ":tada:"))[.dwEmoji], "the full analysis was adopted and styled")
        XCTAssertEqual(c.lastAnalysisFallback, "reconciled")
    }

    func testAnEqualResultChangesNothing() {
        let h = make()
        let c = h.coordinator
        h.type("x")
        h.type("y")
        XCTAssertEqual(c.incrementalAnalyses, 1)
        let full = c.fullAnalyses, restyles = c.incrementalRestyles + c.fullRestyles
        var done = false
        let edits = h.recordEdits {
            let geometry = h.recordGeometry { done = spin { c.reconciliations == 1 } }
            XCTAssertEqual(geometry.clip, 0)
            XCTAssertEqual(geometry.height, 0)
        }
        XCTAssertTrue(done)
        XCTAssertEqual(edits, [], "the storage is not written")
        XCTAssertEqual(c.reconcileMismatches, 0)
        XCTAssertEqual(c.fullAnalyses, full, "nothing adopted")
        XCTAssertEqual(c.incrementalRestyles + c.fullRestyles, restyles, "nothing restyled")
        XCTAssertFalse(c.incrementalSinceFull)
    }

    func testAKeyTypedDuringTheFullAnalysisDiscardsIt() {
        let h = make()
        let c = h.coordinator
        let gate = DispatchSemaphore(value: 0)
        c.reconcileAnalyze = { text in gate.wait(); return IncrementalAnalysis.analyzeFully(text) }
        h.type("x")
        c.onReconcileMismatch = { kinds in XCTFail("a stale full analysis was adopted: \(kinds)") }
        c.corruptIncrementalAnalysis = { a in a.emoji = [] }
        h.type("y")                                         // (wrong, so adopting the stale result would show)
        c.corruptIncrementalAnalysis = nil
        XCTAssertTrue(spin { c.reconcilesStarted == 1 })
        h.type("z")                                         // (the text the running analysis read is gone)
        gate.signal()
        XCTAssertTrue(spin { c.reconcileDiscarded == 1 })
        XCTAssertEqual(c.reconcileMismatches, 0)
        XCTAssertTrue(spin { c.reconcilesStarted == 2 })    // (the pause after "z" checks the current text)
        gate.signal()
        XCTAssertTrue(spin { c.reconciliations == 1 })
        XCTAssertEqual(c.reconcileMismatches, 0, "the analysis after \"z\" is right (its state was never corrupted)")
        XCTAssertEqual(c.analysis, MarkdownAnalyzer.analyze(h.textView.string))
    }

    func testItNeverRunsBetweenKeysCloserThanTheDelay() {
        let h = make()
        let c = h.coordinator
        c.reconcileDelay = 0.25
        for ch in "abcdefgh" {
            h.type(String(ch))
            spin(for: 0.05)
        }
        XCTAssertEqual(c.reconcilesStarted, 0, "a fast typist is never interrupted")
        XCTAssertTrue(spin { c.reconciliations == 1 })
        XCTAssertEqual(c.reconcilesStarted, 1)
    }

    func testWithTheSwitchOffItDoesNotExist() {
        let h = make(on: false)
        let c = h.coordinator
        h.type("x")
        h.type("y")
        spin(for: 0.3)
        XCTAssertEqual(c.incrementalAnalyses, 0)
        XCTAssertEqual(c.reconcilesStarted, 0)
        XCTAssertNil(c.reconcileTimer)
    }
}

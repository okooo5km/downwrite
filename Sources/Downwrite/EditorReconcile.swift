import AppKit
import os
import DownwriteCore

/// The safety net under the incremental analysis (2026-11-28-perf, K2 item 3), okooo5km(十里).
///
/// A clean fuzz of a million edits is evidence, not proof. So when an incremental analysis has been used since the last full one, ONE
/// full analysis of the text runs once typing pauses (`reconcileDelay` after the last analysis; every analysis cancels and restarts
/// the wait, so it never runs between keys closer than that), on a background queue: `MarkdownAnalyzer` is pure Core, and the shared
/// state it touches is safe off the main thread (`DataTableSyntax`'s card cache is behind a lock, the emoji table is a `static let`,
/// cmark-gfm registers its extensions once through `CMARK_RUN_ONCE`; the highlight and formula caches belong to the styler and the
/// math renderer, which the analysis never calls; the export already analyses on a detached task). The comparison with what the editor
/// shows runs there too, so the common case (equal) costs the main thread one closure that checks a counter and keeps the fresh state
/// (which also drops whatever the chain of incremental states carried: the next edit starts from a full analysis's cuts and parts).
/// The result counts only if no analysis ran meanwhile (`reconcileGeneration`, not the text). A difference is adopted through the
/// ordinary `reanalyze` tail (the restyle writes only what differs, DW-024), counted, logged in one line with the kinds of records that
/// differed (no text), and reported to `onReconcileMismatch`, which a DEBUG build without one turns into an assertion. With the switch
/// off none of this exists: no incremental analysis is ever made, so nothing is scheduled.
extension EditorCoordinator {
    private static let reconcileQueue = DispatchQueue(label: "Downwrite.reconcile", qos: .utility)
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Downwrite", category: "analysis")

    /// Called by `analyzeText` after every analysis: an incremental one (re)starts the wait, a full one ends the need.
    func noteAnalysis(incremental: Bool) {
        reconcileGeneration &+= 1
        reconcileTimer?.cancel()
        reconcileTimer = nil
        if incremental { incrementalSinceFull = true }
        guard incrementalSinceFull else { return }
        let work = DispatchWorkItem { [weak self] in self?.startReconcile() }
        reconcileTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + reconcileDelay, execute: work)
    }

    /// A full analysis was adopted for this text: nothing is owed until the next incremental one.
    func noteFullAnalysis() {
        reconcileGeneration &+= 1
        reconcileTimer?.cancel()
        reconcileTimer = nil
        incrementalSinceFull = false
    }

    private func startReconcile() {
        reconcileTimer = nil
        guard incrementalSinceFull, let tv = textView, analysis.length == tv.string.utf16.count else { return }
        let generation = reconcileGeneration
        let text = analyzedText
        let shown = analysis
        let analyze = reconcileAnalyze
        reconcilesStarted += 1
        Self.reconcileQueue.async { [weak self] in
            let fresh = analyze(text)
            let equal = fresh.analysis == shown
            let kinds = equal ? [] : Self.differingKinds(fresh.analysis, shown)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.finishReconcile(fresh, equal: equal, kinds: kinds, generation: generation) }
            }
        }
    }

    private func finishReconcile(_ fresh: AnalysisState, equal: Bool, kinds: [String], generation: Int) {
        guard generation == reconcileGeneration, incrementalAnalysisEnabled else { reconcileDiscarded += 1; return }
        reconciliations += 1
        incrementalSinceFull = false
        analysisState = fresh                     // (the next edit starts from a full analysis, equal or not)
        guard !equal else { return }
        reconcileMismatches += 1
        Self.log.error("incremental analysis differed from a full one; adopted the full analysis (\(kinds.joined(separator: ","), privacy: .public))")
        adoptedAnalysis = fresh
        reanalyze()                               // (`analyzeText` takes `adoptedAnalysis`; the restyle writes only what differs)
        if let report = onReconcileMismatch { report(kinds) } else {
            #if DEBUG
            assertionFailure("incremental analysis differed from a full one: \(kinds)")
            #endif
        }
    }

    /// The stored properties of `MarkdownAnalysis` that differ (by name only: a field report must not carry the document's text).
    nonisolated static func differingKinds(_ a: MarkdownAnalysis, _ b: MarkdownAnalysis) -> [String] {
        zip(Mirror(reflecting: a).children, Mirror(reflecting: b).children).compactMap { x, y in
            String(describing: x.value) == String(describing: y.value) ? nil : (x.label ?? "?")
        }
    }
}

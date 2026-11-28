import AppKit
import DownwriteCore

/// The one place that decides how an edit is analysed (2026-11-28-perf, K2): `IncrementalAnalysis` (Core) re-analyses a window of the
/// document around the storage's recorded edit and stitches it into the previous analysis, giving exactly `MarkdownAnalyzer.analyze` of
/// the new text, or runs the full analysis when that is not proven. Switched by `incrementalAnalysis` in the defaults (ON unless set
/// to false, read when the editor is made; the gate, `IncrementalGateTests.testGate`, 500,000 chained edits twice with no difference,
/// was met and the maintainer turned it on, 2026-11-28). Off, this is exactly the old path: `MarkdownAnalyzer.analyze(text)`. On, a full analysis
/// off the main thread checks the result once typing pauses (EditorReconcile.swift). okooo5km(十里)
extension EditorCoordinator {
    static let incrementalAnalysisKey = "incrementalAnalysis"

    /// Whether the incremental analysis is on (missing: on; `defaults write … incrementalAnalysis -bool false` turns it off).
    static var incrementalAnalysisDefault: Bool {
        UserDefaults.standard.object(forKey: incrementalAnalysisKey) as? Bool ?? true
    }

    /// The analysis of `text`, the storage's current text. With the switch on and an edit recorded since the text was last analysed
    /// (`editedSinceStyle`, which `restyle` reads afterwards too), from the previous state and that edit.
    func analyzeText(_ text: String) -> MarkdownAnalysis {
        guard incrementalAnalysisEnabled else {
            analysisState = nil
            return MarkdownAnalyzer.analyze(text)
        }
        let length = text.utf16.count
        if let adopted = adoptedAnalysis {                // (the safety net's full analysis of this text: EditorReconcile.swift)
            adoptedAnalysis = nil
            if adopted.analysis.length == length {
                analysisState = adopted
                lastAnalysisFallback = "reconciled"
                fullAnalyses += 1
                noteFullAnalysis()
                return adopted.analysis
            }
        }
        if let state = analysisState, let edited = editedSinceStyle.range, edited.length >= editedSinceStyle.delta,
           NSMaxRange(edited) <= length, state.analysis.length + editedSinceStyle.delta == length {
            let replacement = (text as NSString).substring(with: edited)
            let edit = TextEdit(range: NSRange(location: edited.location, length: edited.length - editedSinceStyle.delta),
                                replacement: replacement, selection: NSRange(location: NSMaxRange(edited), length: 0))
            let outcome = IncrementalAnalysis.analyze(text, after: state, edit: edit)
            analysisState = outcome.state
            lastAnalysisFallback = outcome.fallbackReason
            if outcome.isIncremental { incrementalAnalyses += 1 } else { fullAnalyses += 1 }
            if verifyIncrementalAnalysis, outcome.isIncremental {
                let full = MarkdownAnalyzer.analyze(text)
                if full != outcome.state.analysis { onIncrementalAnalysisMismatch?(text, edit) }
            }
            guard outcome.isIncremental else { noteFullAnalysis(); return outcome.state.analysis }
            noteAnalysis(incremental: true)
            var result = outcome.state.analysis
            corruptIncrementalAnalysis?(&result)
            return result
        }
        let state = IncrementalAnalysis.analyzeFully(text)
        analysisState = state
        lastAnalysisFallback = "no edit recorded"
        fullAnalyses += 1
        noteFullAnalysis()
        return state.analysis
    }
}

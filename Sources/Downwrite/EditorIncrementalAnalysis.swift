import AppKit
import DownwriteCore

/// The one place that decides how an edit is analysed (2026-11-28-perf, K2): `IncrementalAnalysis` (Core) re-analyses a window of the
/// document around the storage's recorded edit and stitches it into the previous analysis, giving exactly `MarkdownAnalyzer.analyze` of
/// the new text, or runs the full analysis when that is not proven. Switched by `incrementalAnalysis` in the defaults (OFF unless set
/// to true, read when the editor is made): the big fuzz (`IncrementalAnalysisTests.testBigFuzz`) still finds rare differences, so it
/// stays off until it finds none. Off, this is exactly the old path: `MarkdownAnalyzer.analyze(text)`. okooo5km(十里)
extension EditorCoordinator {
    static let incrementalAnalysisKey = "incrementalAnalysis"

    /// Whether the defaults turn the incremental analysis on (missing: off).
    static var incrementalAnalysisDefault: Bool {
        UserDefaults.standard.object(forKey: incrementalAnalysisKey) as? Bool ?? false
    }

    /// The analysis of `text`, the storage's current text. With the switch on and an edit recorded since the text was last analysed
    /// (`editedSinceStyle`, which `restyle` reads afterwards too), from the previous state and that edit.
    func analyzeText(_ text: String) -> MarkdownAnalysis {
        guard incrementalAnalysisEnabled else {
            analysisState = nil
            return MarkdownAnalyzer.analyze(text)
        }
        let length = text.utf16.count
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
            return outcome.state.analysis
        }
        let state = IncrementalAnalysis.analyzeFully(text)
        analysisState = state
        lastAnalysisFallback = "no edit recorded"
        fullAnalyses += 1
        return state.analysis
    }
}

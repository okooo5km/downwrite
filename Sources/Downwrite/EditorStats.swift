import AppKit
import SwiftUI
import DownwriteCore

/// The status pill's numbers (word count and reading time), fed by the editor (2026-11-27-perf-pass, stage 8), okooo5km(十里).
///
/// The pill used to take the document's text as its input and build `DocumentStats` of the whole text in `body`, on the main thread, on
/// every key: about 14 ms a key in an 1,800-line document, 69 % of the main thread's time while typing (a grapheme walk for the
/// character count and the line count, a scalar walk for the words), and SwiftUI compared the old and the new text (both a document
/// long) to decide that the pill had changed. Nobody reads a word count within the frame of a keystroke, so the count is derived data
/// made off the key path: the coordinator counts once typing pauses (`statsDelay`), on a background queue, from a copy of the text, and
/// publishes only if no edit happened meanwhile (`statsGeneration`); until then the pill keeps the last numbers. Opening a document
/// and a reload from disk count at once (no delay), so the pill is right before the first key.
@MainActor
final class DocumentStatsModel: ObservableObject {
    /// nil until the first count arrives (the pill shows nothing until then, as for an empty document).
    @Published private(set) var stats: DocumentStats?

    init() { noteRender(\.windowModels) }

    func publish(_ new: DocumentStats) {
        if stats != new { stats = new }
    }
}

extension EditorCoordinator {
    private static let statsQueue = DispatchQueue(label: "Downwrite.stats", qos: .utility)

    /// What the pill counts: the whole document, except a huge one (over 2,000,000 UTF-16 units), which shows no count, as before.
    nonisolated static func countStats(_ text: String) -> DocumentStats {
        text.utf16.count < 2_000_000 ? DocumentStats(text) : DocumentStats("")
    }

    /// The text changed (a key, a paste, a reload, opening): count again `delay` seconds from now, unless another change comes first.
    func scheduleStatsCount(after delay: TimeInterval) {
        guard statsModel != nil, textView != nil else { return }
        statsGeneration &+= 1
        statsTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.startStatsCount() }
        statsTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func startStatsCount() {
        statsTimer = nil
        guard statsModel != nil, let tv = textView else { return }
        let generation = statsGeneration
        let text = tv.string                      // (an immutable copy: the background count never sees the storage change)
        let count = statsCount
        statsCountsStarted += 1
        Self.statsQueue.async { [weak self] in
            let stats = count(text)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.finishStatsCount(stats, generation: generation) }
            }
        }
    }

    private func finishStatsCount(_ stats: DocumentStats, generation: Int) {
        guard generation == statsGeneration else { return }       // (an edit came meanwhile; its own count is on its way)
        statsModel?.publish(stats)
    }
}

/// Floating word count in a Liquid Glass capsule.
struct StatusPill: View {
    @ObservedObject var model: DocumentStatsModel

    var body: some View {
        let _ = noteRender(\.statusPill)
        let words = model.stats?.words ?? 0
        let minutes = model.stats?.readingMinutes ?? 0
        HStack(spacing: 6) {
            Text("\(words) \(words == 1 ? "word" : "words")")
            if minutes > 0 {
                Text("·").foregroundStyle(.tertiary)
                Text("\(minutes) min")
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassEffect(.regular, in: .capsule)
        .accessibilityIdentifier("status-pill")
        .opacity(words == 0 ? 0 : 1)
    }
}

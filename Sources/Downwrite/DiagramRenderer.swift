import Foundation
import DownwriteCore
import DownwriteDiagrams

/// What one diagram source gives in one theme: the renderer's answer and, for a picture, its draw operations.
struct RenderedDiagram: Sendable {
    let result: DiagramResult
    /// `nil` unless `result` is an SVG the display-list reader understood.
    let drawing: DiagramDrawing?

    /// What the cache charges for keeping it, with its source: the source and SVG text, and the draw operations with
    /// a rough share for what each one holds besides itself (points, path commands, text runs and their strings).
    func cost(source: String) -> Int {
        var bytes = 256 + source.utf8.count
        if case .svg(let svg, _, _) = result { bytes += svg.utf8.count }
        guard let drawing else { return bytes }
        bytes += drawing.ops.count * MemoryLayout<DiagramDrawOp>.stride
        for op in drawing.ops {
            switch op {
            case .shape(let shape):
                switch shape.geometry {
                case .polyline(let points), .polygon(let points): bytes += points.count * MemoryLayout<DiagramPoint>.stride
                case .path(let commands): bytes += commands.count * MemoryLayout<DiagramPathCommand>.stride
                default: break
                }
                bytes += shape.paint.dash.count * MemoryLayout<Double>.stride
            case .text(let text):
                bytes += text.spans.count * MemoryLayout<DiagramTextSpan>.stride
                for span in text.spans { bytes += span.text.utf8.count }
            }
        }
        return bytes
    }
}

/// Renders Mermaid sources natively (plan D11): one `Thread` with the stack `NativeMermaid` needs and a serial queue of
/// work on it, and a bounded least-recently-used cache. Everything but the work itself runs on the main actor, so a cache
/// hit never leaves it. The editor's cards use `shared`; the export uses `export`, with a thread of its own, so an
/// export never waits behind the editor's renders (and cannot time out for that reason). Both read and fill one cache.
///
/// Each card owns a `Slot`. A slot has at most one render in flight; a request made while one is running waits, and
/// only the latest waiting request goes ahead when it finishes (the others get `nil`), so typing in a large diagram
/// cannot pile renders up. A finished render whose request is no longer the slot's latest is cached but answered `nil`.
@MainActor
final class DiagramRenderer {
    /// The editor's cards.
    static let shared = DiagramRenderer(name: "Downwrite diagram renderer")
    /// Print and export (`DocumentOutputController.renderNatively`).
    static let export = DiagramRenderer(name: "Downwrite export diagram renderer")

    /// Per card: one render in flight, the latest request waiting.
    final class Slot {
        fileprivate var busy = false
        fileprivate var latest = 0
        fileprivate var waiters: [CheckedContinuation<Void, Never>] = []
    }

    /// At most this many results are kept…
    static let maxEntries = 64
    /// …and at most this many bytes of source and SVG text and draw operations (`RenderedDiagram.cost(source:)`).
    static let maxBytes = 8 << 20

    private struct Key: Hashable {
        let source: String
        let theme: DiagramTheme
    }

    /// The results, shared by every renderer (all on the main actor).
    private final class Cache {
        var entries: [Key: (value: RenderedDiagram, cost: Int, used: UInt64)] = [:]
        var bytes = 0
        var clock: UInt64 = 0
    }

    private static let sharedCache = Cache()
    private let cache = DiagramRenderer.sharedCache
    private let thread = RenderThread()

    /// How many sources this renderer has handed to `NativeMermaid.render` (cache misses); a test seam.
    private(set) var renderCount = 0

    private init(name: String) {
        thread.stackSize = NativeMermaid.renderThreadStackSize
        thread.qualityOfService = .userInitiated
        thread.name = name
        thread.start()
    }

    /// The cached result for `source` in `theme`, if there is one (it becomes the most recently used).
    func cached(source: String, theme: DiagramTheme) -> RenderedDiagram? {
        let key = Key(source: source, theme: theme)
        guard let hit = cache.entries[key] else { return nil }
        cache.clock += 1
        cache.entries[key]?.used = cache.clock
        return hit.value
    }

    /// The picture for `source` in `theme`: from the cache, or rendered and read on the render thread. With a `slot`,
    /// `nil` means a later request of the same slot superseded this one.
    func render(source: String, theme: DiagramTheme, slot: Slot? = nil) async -> RenderedDiagram? {
        if let hit = cached(source: source, theme: theme) { return hit }
        guard let slot else { return await perform(source: source, theme: theme) }
        slot.latest += 1
        let token = slot.latest
        while slot.busy {
            await withCheckedContinuation { slot.waiters.append($0) }
            if slot.latest != token || Task.isCancelled { return nil }
        }
        // (What was in flight may have been this very source.)
        if let hit = cached(source: source, theme: theme) { return hit }
        // (A card that went away or was edited again while this waited cancelled it: do not render for nobody.)
        if Task.isCancelled { return nil }
        slot.busy = true
        let result = await perform(source: source, theme: theme)
        slot.busy = false
        let waiters = slot.waiters
        slot.waiters = []
        waiters.forEach { $0.resume() }
        return slot.latest == token ? result : nil
    }

    private func perform(source: String, theme: DiagramTheme) async -> RenderedDiagram {
        renderCount += 1
        let result: RenderedDiagram = await withCheckedContinuation { cont in
            thread.enqueue {
                let result = NativeMermaid.render(source, theme: theme)
                var drawing: DiagramDrawing?
                if case .svg(let svg, _, _) = result { drawing = DiagramSVG.parse(svg) }
                cont.resume(returning: RenderedDiagram(result: result, drawing: drawing))
            }
        }
        store(result, for: Key(source: source, theme: theme))
        return result
    }

    private func store(_ value: RenderedDiagram, for key: Key) {
        let cost = value.cost(source: key.source)
        guard cost <= Self.maxBytes else { return }
        if let old = cache.entries[key] { cache.bytes -= old.cost }
        cache.clock += 1
        cache.entries[key] = (value, cost, cache.clock)
        cache.bytes += cost
        while cache.entries.count > Self.maxEntries || cache.bytes > Self.maxBytes {
            guard let oldest = cache.entries.min(by: { $0.value.used < $1.value.used }) else { break }
            cache.bytes -= oldest.value.cost
            cache.entries[oldest.key] = nil
        }
    }

    /// Tests: forget every result (the cache is shared, so for every renderer).
    func clearCache() {
        cache.entries = [:]
        cache.bytes = 0
    }

    /// Tests: what the cache holds.
    var cacheStatistics: (entries: Int, bytes: Int) { (cache.entries.count, cache.bytes) }

    /// Tests: true once the render thread has registered the diagram fonts, which it does before its first job.
    var threadRegisteredFonts: Bool { thread.fontsRegistered }

    /// Tests: runs `job` on this renderer's thread, in turn with its renders (a job that waits holds every render behind it).
    func runOnRenderThread(_ job: @escaping @Sendable () -> Void) {
        thread.enqueue(job)
    }
}

/// One thread with a large stack that runs jobs one at a time, in order.
private final class RenderThread: Thread, @unchecked Sendable {
    private let condition = NSCondition()
    private var jobs: [() -> Void] = []

    var fontsRegistered: Bool {
        condition.lock()
        defer { condition.unlock() }
        return registeredFonts
    }

    func enqueue(_ job: @escaping () -> Void) {
        condition.lock()
        jobs.append(job)
        condition.signal()
        condition.unlock()
    }

    /// True once this thread has registered the diagram fonts (below); read by tests.
    private(set) var registeredFonts = false

    override func main() {
        // The canvas draws with the bundled Inter faces, and registering them takes about 6 ms: left to the first draw of the
        // first diagram card, that was a missed frame in the middle of a scroll (2026-11-28-everyday-ops, review). A picture
        // is rendered here before it can be drawn, so the fonts are registered here first, off the main thread.
        DiagramFonts.ensureRegistered()
        condition.lock()
        registeredFonts = true
        condition.unlock()
        while true {
            condition.lock()
            while jobs.isEmpty { condition.wait() }
            let job = jobs.removeFirst()
            condition.unlock()
            autoreleasepool { job() }
        }
    }
}

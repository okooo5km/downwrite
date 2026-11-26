import Foundation
import DownwriteCore
import DownwriteDiagrams

/// What one diagram source gives in one theme: the renderer's answer and, for a picture, its draw operations.
struct RenderedDiagram: Sendable {
    let result: DiagramResult
    /// `nil` unless `result` is an SVG the display-list reader understood.
    let drawing: DiagramDrawing?

    /// What the cache charges for keeping it: the SVG text and the draw operations.
    var cost: Int {
        var bytes = 256
        if case .svg(let svg, _, _) = result { bytes += svg.utf8.count }
        if let drawing { bytes += drawing.ops.count * MemoryLayout<DiagramDrawOp>.stride }
        return bytes
    }
}

/// Renders Mermaid sources natively (plan D11): one shared object, one `Thread` with the stack `NativeMermaid` needs and
/// a serial queue of work on it, and a bounded least-recently-used cache. Everything but the work itself runs on the
/// main actor, so a cache hit never leaves it.
///
/// Each card owns a `Slot`. A slot has at most one render in flight; a request made while one is running waits, and
/// only the latest waiting request goes ahead when it finishes (the others get `nil`), so typing in a large diagram
/// cannot pile renders up. A finished render whose request is no longer the slot's latest is cached but answered `nil`.
@MainActor
final class DiagramRenderer {
    static let shared = DiagramRenderer()

    /// Per card: one render in flight, the latest request waiting.
    final class Slot {
        fileprivate var busy = false
        fileprivate var latest = 0
        fileprivate var waiters: [CheckedContinuation<Void, Never>] = []
    }

    /// At most this many results are kept…
    static let maxEntries = 64
    /// …and at most this many bytes of SVG text and draw operations (`RenderedDiagram.cost`).
    static let maxBytes = 8 << 20

    private struct Key: Hashable {
        let source: String
        let theme: DiagramTheme
    }

    private var cache: [Key: (value: RenderedDiagram, used: UInt64)] = [:]
    private var cachedBytes = 0
    private var clock: UInt64 = 0
    private let thread = RenderThread()

    /// How many sources have been handed to `NativeMermaid.render` (cache misses); a test seam.
    private(set) var renderCount = 0

    private init() {
        thread.stackSize = NativeMermaid.renderThreadStackSize
        thread.qualityOfService = .userInitiated
        thread.name = "Downwrite diagram renderer"
        thread.start()
    }

    /// The cached result for `source` in `theme`, if there is one (it becomes the most recently used).
    func cached(source: String, theme: DiagramTheme) -> RenderedDiagram? {
        let key = Key(source: source, theme: theme)
        guard let hit = cache[key] else { return nil }
        clock += 1
        cache[key] = (hit.value, clock)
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
            if slot.latest != token { return nil }
        }
        // (What was in flight may have been this very source.)
        if let hit = cached(source: source, theme: theme) { return hit }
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
        let cost = value.cost
        guard cost <= Self.maxBytes else { return }
        if let old = cache[key] { cachedBytes -= old.value.cost }
        clock += 1
        cache[key] = (value, clock)
        cachedBytes += cost
        while cache.count > Self.maxEntries || cachedBytes > Self.maxBytes {
            guard let oldest = cache.min(by: { $0.value.used < $1.value.used }) else { break }
            cachedBytes -= oldest.value.value.cost
            cache[oldest.key] = nil
        }
    }

    /// Tests: forget every result.
    func clearCache() {
        cache = [:]
        cachedBytes = 0
    }

    /// Tests: what the cache holds.
    var cacheStatistics: (entries: Int, bytes: Int) { (cache.count, cachedBytes) }
}

/// One thread with a large stack that runs jobs one at a time, in order.
private final class RenderThread: Thread, @unchecked Sendable {
    private let condition = NSCondition()
    private var jobs: [() -> Void] = []

    func enqueue(_ job: @escaping () -> Void) {
        condition.lock()
        jobs.append(job)
        condition.signal()
        condition.unlock()
    }

    override func main() {
        while true {
            condition.lock()
            while jobs.isEmpty { condition.wait() }
            let job = jobs.removeFirst()
            condition.unlock()
            autoreleasepool { job() }
        }
    }
}

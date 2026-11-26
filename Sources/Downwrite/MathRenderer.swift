import AppKit
import CoreText
import DownwriteCore
import SwiftMath

/// The one place that talks to the vendored SwiftMath (`Vendor/SwiftMath`, `PATCHES.md`): it typesets a LaTeX source into a
/// `MathLayout` that the editor, the display card and the export draw or outline. Nothing else in the app imports SwiftMath.
enum MathRenderer {
    /// The math font's file name in `Sources/Downwrite/Resources` (`.otf` plus its math-table `.plist`).
    static let fontName = "latinmodern-math"

    /// Points the vendored SwiftMath at Downwrite's resources (patch P1) and picks TeX's layout conventions (limits beside the
    /// operator and script-size fractions in text style), once. A Swift `static let` is initialised exactly once, thread-safely.
    static func configure() { _ = configured }

    /// How many threads the editor's cache may typeset on when a restyle meets many new formulas at once (D8). Tests set it to 1, so
    /// every formula is typeset on the calling thread and its cost shows in that thread's CPU time.
    static var parallelism = ProcessInfo.processInfo.activeProcessorCount

    private static let configured: Void = {
        MTFont.fontFile = { name, ext in AppResources.url(name, ext) }
        MTLayoutConventions.current = .tex
    }()

    /// Typesets `source` (the text between the delimiters, as typed) at `size` points: display style for a block or `$$…$$`,
    /// text style for `$…$`. Safe to call from any thread at once; never throws or traps on bad LaTeX, which comes back as a
    /// layout whose `failure` says why.
    static func typeset(_ source: String, display: Bool, size: CGFloat) -> MathLayout {
        configure()
        // D8: a source over the limits never reaches SwiftMath (deep nesting makes it slow without bound).
        switch MathLimits.check(source) {
        case .tooLong?: return MathLayout(failure: MathFailure(kind: .tooLong))
        case .tooDeep?: return MathLayout(failure: MathFailure(kind: .tooDeep))
        case nil: break
        }
        guard let font = MTFontManager.manager.latinModernFont(withSize: size) else {
            return MathLayout(failure: MathFailure(kind: .fontMissing))
        }
        var error: NSError?
        let list = MTMathListBuilder.build(fromString: source, error: &error)
        if let error {
            return MathLayout(failure: MathFailure(code: error.code, message: error.localizedDescription))
        }
        guard let list,
              let display = MTTypesetter.createLineForMathList(list, font: font, style: display ? .display : .text, maxWidth: 0)
        else {
            return MathLayout(failure: MathFailure(kind: .internalError))
        }
        return MathLayout(display: display)
    }
}

/// Why a formula could not be typeset: the `MathError.Kind` (Core) and the pieces of source its sentence names, read from SwiftMath's
/// error code and its fixed message (pinned by the vendored copy, `Vendor/SwiftMath`). `note` is what the reader is shown (R17);
/// `message` is SwiftMath's own text, for logs and tests only.
struct MathFailure: Equatable, Sendable {
    let kind: MathError.Kind
    let message: String
    /// The offending piece of source (a command, a delimiter, an environment's name, what is missing), or empty.
    let detail: String
    /// A second piece some kinds name: the command a bad delimiter follows, the `\begin` an `\end` does not close.
    let context: String

    init(kind: MathError.Kind, message: String = "", detail: String = "", context: String = "") {
        self.kind = kind
        self.message = message
        self.detail = detail
        self.context = context
    }

    /// The one sentence shown for this failure.
    var note: String { MathError.note(kind: kind, detail: detail, context: context) }

    /// Reads SwiftMath's error `code` and `message` (every `setError` and `NSError` in `MTMathListBuilder` and `MTMathAtomFactory`).
    init(code: Int, message: String) {
        func after(_ prefix: String) -> String? {
            message.hasPrefix(prefix) ? String(message.dropFirst(prefix.count)) : nil
        }
        func command(_ name: String) -> String { name.hasPrefix("\\") ? name : "\\" + name }
        switch code {
        case 1:
            // "Missing closing brace"; "Mismatched braces." and "Mismatched braces: <source>" are a `}` with no `{`.
            self.init(kind: message.hasPrefix("Mismatched braces") ? .extraClosingBrace : .mismatchBraces, message: message)
        case 2:
            if let name = after("Invalid command ") {
                self.init(kind: .invalidCommand, message: message, detail: name)
            } else if message.hasPrefix("Missing operator name") {
                self.init(kind: .missingOperatorName, message: message)
            } else if let rest = after("Unsupported \\not"), rest.hasSuffix(" combination") {
                let negated = String(rest.dropLast(" combination".count))      // (`\not 3` reports a bare backslash)
                self.init(kind: .unsupportedNot, message: message, detail: negated == "\\" ? "" : negated)
            } else {
                self.init(kind: .invalidCommand, message: message)
            }
        case 3:
            let missing: String
            if let c = after("Expected character not found: ") { missing = c }
            else if message.hasPrefix("Missing alignment specifier") { missing = "l, c or r after [" }
            else if message.hasPrefix("Missing ] ") { missing = "]" }
            else if let c = after("Missing ") { missing = c }
            else { missing = "" }
            self.init(kind: .characterNotFound, message: message, detail: missing)
        case 4:
            self.init(kind: .missingDelimiter, message: message, detail: after("Missing delimiter for ").map(command) ?? "")
        case 5:
            // "Invalid delimiter for \Big: x", or "for left: x" from the boundary reader. A delimiter of more than one character was a
            // command: `\left\foo` reports `foo`.
            if let rest = after("Invalid delimiter for "), let colon = rest.range(of: ": ") {
                let delimiter = String(rest[colon.upperBound...])
                self.init(kind: .invalidDelimiter, message: message, detail: delimiter.count > 1 ? command(delimiter) : delimiter,
                          context: command(String(rest[..<colon.lowerBound])))
            } else {
                self.init(kind: .invalidDelimiter, message: message)
            }
        case 8:
            if let name = after("Unknown environment ") {
                self.init(kind: .invalidEnv, message: message, detail: name)
            } else if let rest = after("Begin environment name "), let split = rest.range(of: " does not match end name: ") {
                let begin = String(rest[..<split.lowerBound])
                let end = String(rest[split.upperBound...])
                if begin == "(none)" { self.init(kind: .missingBegin, message: message) }
                else { self.init(kind: .mismatchedEnd, message: message, detail: end, context: begin) }
            } else if let rest = after("Invalid alignment specifier: ") {
                self.init(kind: .invalidAlignment, message: message, detail: String(rest.prefix { $0 != "." }))
            } else {
                self.init(kind: .invalidEnv, message: message)
            }
        case 12:
            // "split environment can have at most 2 columns", "cases environment can have 1 or 2 columns", …
            let name = message.components(separatedBy: " environment").first ?? ""
            self.init(kind: .invalidNumColumns, message: message, detail: name.contains(" ") ? "" : name)
        case 14:
            self.init(kind: .invalidLimits, message: message, detail: message.hasPrefix("No limits") ? "\\nolimits" : "\\limits")
        default:
            self.init(kind: MathError.Kind(code: code), message: message)
        }
    }
}

/// A typeset formula, or the reason it is not one. Metrics are in points at the size it was typeset at, with the baseline at
/// y = 0: `ascent` above it, `descent` below it. Built once and then only read, except for the colour the display is drawn
/// in, which `draw` sets on the main thread.
final class MathLayout: @unchecked Sendable {
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    let failure: MathFailure?
    private let display: MTMathListDisplay?

    init(display: MTMathListDisplay) {
        self.display = display
        width = display.width
        ascent = display.ascent
        descent = display.descent
        failure = nil
    }

    init(failure: MathFailure) {
        display = nil
        width = 0
        ascent = 0
        descent = 0
        self.failure = failure
    }

    var isTypeset: Bool { display != nil }
    var height: CGFloat { ascent + descent }

    /// Draws the formula with its baseline's left end at `baseline`, in a **flipped** context (y grows downward, as in an
    /// `NSTextView`), scaled uniformly by `scale` around that point. Does nothing for a failure.
    func draw(in context: CGContext, baseline: CGPoint, scale: CGFloat = 1, color: NSColor) {
        guard let display else { return }
        // The CTLine display's setter rebuilds its line (and traps on nil), so set the colour only when it changes.
        if !(display.textColor?.isEqual(color) ?? false) { display.textColor = color }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: baseline.x, y: baseline.y)
        context.scaleBy(x: scale, y: -scale)
        context.textMatrix = .identity
        // Fraction bars and radicals stroke through NSBezierPath, which draws into the current NSGraphicsContext.
        let isCurrent = NSGraphicsContext.current?.cgContext === context
        if !isCurrent {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        }
        display.draw(context)
        if !isCurrent { NSGraphicsContext.restoreGraphicsState() }
    }
}

/// The editor's cache of typeset formulas, keyed by (source, style, size), so a formula is typeset once and reused while
/// typing elsewhere (R19), plus the two widths the kern of a hidden formula is made of (D4). It is bounded: a full restyle is a
/// pass (`beginPass`/`endPass`), and once the cache holds over 2 × the document's formulas + 512 entries the entries that pass did
/// not touch are dropped. It belongs to one `MarkdownStyler` and is used only where the styler is, on the main thread (it is not
/// `@MainActor` because the styler is not; `prewarm` is the one place that typesets on other threads, and it writes the results back
/// on the calling one).
final class MathCache {
    struct Key: Hashable {
        let source: String
        let display: Bool
        let size: CGFloat
    }

    /// The text of a hidden formula (delimiters included) and the font its first character keeps.
    struct WidthKey: Hashable {
        let text: String
        let fontName: String
        let fontSize: CGFloat
    }

    private var entries: [Key: MathLayout] = [:]
    private var widths: [WidthKey: (first: CGFloat, rest: CGFloat)] = [:]
    private var touched: Set<Key>?
    private var touchedWidths: Set<WidthKey>?
    /// How many times this cache has called the typesetter (tests: typing outside a formula must not raise it).
    private(set) var typesetCount = 0
    /// Testing seam (mutation M6): when false every lookup typesets again.
    var isEnabled = true

    var count: Int { entries.count }

    /// Spare room over the document's own formulas before a pass drops anything.
    static let slack = 512

    func layout(_ source: String, display: Bool, size: CGFloat) -> MathLayout {
        let key = Key(source: source, display: display, size: size)
        touched?.insert(key)
        if isEnabled, let hit = entries[key] { return hit }
        typesetCount += 1
        let layout = MathRenderer.typeset(source, display: display, size: size)
        entries[key] = layout
        return layout
    }

    /// Typesets the keys not in the cache yet on several threads at once, when there are enough of them to be worth it (opening a
    /// document with many formulas). With `MathRenderer.parallelism` 1 it does nothing, and `layout` typesets each on first use.
    func prewarm(_ keys: [Key]) {
        guard isEnabled, MathRenderer.parallelism > 1 else { return }
        var seen = Set<Key>()
        let misses = keys.filter { entries[$0] == nil && seen.insert($0).inserted }
        guard misses.count > 16 else { return }
        var results = [MathLayout?](repeating: nil, count: misses.count)
        results.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let buffer = out          // (each iteration writes its own slot)
            DispatchQueue.concurrentPerform(iterations: misses.count) { i in
                let k = misses[i]
                buffer[i] = MathRenderer.typeset(k.source, display: k.display, size: k.size)
            }
        }
        for (k, layout) in zip(misses, results) { if let layout { entries[k] = layout } }
        typesetCount += misses.count
    }

    /// The advance of `text`'s first character in `font` and of the rest in `hidden` (the 0.1 pt font hidden syntax is set in):
    /// the kern on the first character is the formula's width minus both, so the formula advances exactly its width.
    func hiddenWidths(of text: String, font: NSFont, hidden: NSFont) -> (first: CGFloat, rest: CGFloat) {
        let key = WidthKey(text: text, fontName: font.fontName, fontSize: font.pointSize)
        touchedWidths?.insert(key)
        if isEnabled, let hit = widths[key] { return hit }
        let ns = NSString(string: text)
        guard ns.length > 0 else { return (0, 0) }
        let firstLength = ns.rangeOfComposedCharacterSequence(at: 0).length
        let first = ns.substring(to: firstLength).size(withAttributes: [.font: font]).width
        let rest = ns.substring(from: firstLength).size(withAttributes: [.font: hidden]).width
        widths[key] = (first, rest)
        return (first, rest)
    }

    /// A full restyle starts: from now on, note which entries are used.
    func beginPass() {
        touched = []
        touchedWidths = []
    }

    /// The full restyle is over: if the cache has grown past 2 × `formulas` + `slack`, drop what it did not use.
    func endPass(formulas: Int) {
        defer { touched = nil; touchedWidths = nil }
        let limit = 2 * formulas + Self.slack
        if entries.count > limit, let touched { entries = entries.filter { touched.contains($0.key) } }
        if widths.count > limit, let touchedWidths { widths = widths.filter { touchedWidths.contains($0.key) } }
    }

    func removeAll() {
        entries.removeAll()
        widths.removeAll()
    }
}

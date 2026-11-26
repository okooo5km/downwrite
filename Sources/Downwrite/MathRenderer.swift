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
        case .tooLong?: return MathLayout(failure: MathFailure(kind: .tooLong, message: "", detail: ""))
        case .tooDeep?: return MathLayout(failure: MathFailure(kind: .tooDeep, message: "", detail: ""))
        case nil: break
        }
        guard let font = MTFontManager.manager.latinModernFont(withSize: size) else {
            return MathLayout(failure: MathFailure(kind: .fontMissing, message: "", detail: ""))
        }
        var error: NSError?
        let list = MTMathListBuilder.build(fromString: source, error: &error)
        if let error {
            return MathLayout(failure: MathFailure(code: error.code, message: error.localizedDescription))
        }
        guard let list,
              let display = MTTypesetter.createLineForMathList(list, font: font, style: display ? .display : .text, maxWidth: 0)
        else {
            return MathLayout(failure: MathFailure(kind: .parse(code: MathFailure.internalErrorCode), message: "", detail: ""))
        }
        return MathLayout(display: display)
    }
}

/// Why a formula could not be typeset. `kind` carries SwiftMath's error code (1 to 14, pinned by the vendored copy) or one of
/// Downwrite's own reasons; `detail` is the offending piece of source taken from SwiftMath's fixed message. The sentence shown
/// to the reader is written in Core from these (`MathError`, step 6), never from `message`.
struct MathFailure: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// A SwiftMath parse error, `MTParseErrors` raw value.
        case parse(code: Int)
        /// The math font or its table could not be loaded (a broken bundle).
        case fontMissing
        /// Over `MathLimits.maxLength` UTF-16 units (D8).
        case tooLong
        /// Nested deeper than `MathLimits.maxDepth` (D8).
        case tooDeep
    }

    /// SwiftMath's `MTParseErrors.internalError`.
    static let internalErrorCode = 13

    let kind: Kind
    /// SwiftMath's own message, for logs and tests only.
    let message: String
    let detail: String

    init(kind: Kind, message: String, detail: String) {
        self.kind = kind
        self.message = message
        self.detail = detail
    }

    init(code: Int, message: String) {
        self.init(kind: .parse(code: code), message: message, detail: Self.detail(code: code, message: message))
    }

    /// The offending piece in SwiftMath's message. Step 6 extends this to every code; today it reads the command of
    /// `invalidCommand` ("Invalid command \foo" → `\foo`).
    private static func detail(code: Int, message: String) -> String {
        switch code {
        case 2:
            let prefix = "Invalid command "
            return message.hasPrefix(prefix) ? String(message.dropFirst(prefix.count)) : ""
        default:
            return ""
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
/// typing elsewhere (R19). Step 4 adds the two kern widths and the bound (drop what the last full restyle did not touch once it
/// holds over 2 × the document's formulas + 512 entries).
@MainActor
final class MathCache {
    struct Key: Hashable {
        let source: String
        let display: Bool
        let size: CGFloat
    }

    private var entries: [Key: MathLayout] = [:]
    /// How many times this cache has called the typesetter (tests: typing outside a formula must not raise it).
    private(set) var typesetCount = 0

    var count: Int { entries.count }

    func layout(_ source: String, display: Bool, size: CGFloat) -> MathLayout {
        let key = Key(source: source, display: display, size: size)
        if let hit = entries[key] { return hit }
        typesetCount += 1
        let layout = MathRenderer.typeset(source, display: display, size: size)
        entries[key] = layout
        return layout
    }

    func removeAll() { entries.removeAll() }
}

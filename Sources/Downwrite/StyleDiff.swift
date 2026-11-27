import AppKit

/// Copies the look of a styled copy of the text onto the editor's text storage, writing only the attribute runs that differ.
///
/// The styler used to begin every restyle with `setAttributes` over the whole document. NSTextStorage reports that as an attribute edit
/// over the whole text, so the layout manager threw away the layout of the entire document on every keystroke; with non-contiguous layout
/// the text view's height then fell back to an estimate, the clip view clamped its scroll position to it, and layout grew both back inside
/// the same keystroke — the view flashed about a line lower near the end of a long document (DW-024). Styling a detached copy and writing
/// the difference leaves the final attributes exactly as before while invalidating only the lines whose look really changed: none at all
/// for a letter typed into plain text.
enum StyleDiff {
    /// Makes `storage`'s attributes equal to `styled`'s (which must hold the same text) and returns the number of ranges written. Writes
    /// nothing, and does not even begin an edit, when they are already equal. Equality is `CFEqual` on the attribute dictionaries (what
    /// `NSDictionary`'s `isEqual` does), so every attribute value must compare by value (`NSFont`, `NSColor`, `NSParagraphStyle` and the
    /// editor's own marks do).
    ///
    /// The runs are read through Core Foundation, which hands back the storage's own dictionaries: going through Swift's
    /// `[NSAttributedString.Key: Any]` bridged two dictionaries per run, and a document whose code is highlighted has about a dozen times
    /// the runs of one without (syntax highlighting, finishing pass: 0.26 s of a debug keystroke for 60,000 runs).
    @discardableResult
    static func apply(_ styled: NSAttributedString, to storage: NSTextStorage) -> Int {
        apply(styled, to: storage, in: [NSRange(location: 0, length: min(styled.length, storage.length))])
    }

    /// The same, looking only inside `ranges` (sorted, not overlapping): what an edit restyled line by line can have changed.
    @discardableResult
    static func apply(_ styled: NSAttributedString, to storage: NSTextStorage, in ranges: [NSRange]) -> Int {
        let length = min(styled.length, storage.length)
        guard length > 0 else { return 0 }
        var writes: [(range: NSRange, attributes: CFDictionary)] = []
        let source = styled as CFAttributedString, target = storage as CFAttributedString
        let compare = styled.length == storage.length              // (different texts: a programming error; write everything rather than guess)
        for region in ranges {
        let regionEnd = min(NSMaxRange(region), length)
        var location = max(0, region.location)
        while location < regionEnd {
            var run = CFRange()
            guard let wanted = CFAttributedStringGetAttributes(source, location, &run) else { break }
            let end = max(location + 1, min(run.location + run.length, regionEnd))
            guard compare else { writes.append((NSRange(location: location, length: end - location), wanted)); location = end; continue }
            var p = location
            var pending: NSRange?                                  // the differing stretch of this run so far
            while p < end {
                var effective = CFRange()
                let current = CFAttributedStringGetAttributes(target, p, &effective)
                let pieceEnd = min(effective.location + effective.length, end)
                let piece = NSRange(location: p, length: max(1, pieceEnd - p))
                if let current, CFEqual(wanted, current) {
                    if let r = pending { writes.append((r, wanted)); pending = nil }
                } else {
                    pending = pending.map { NSRange(location: $0.location, length: NSMaxRange(piece) - $0.location) } ?? piece
                }
                p = NSMaxRange(piece)
            }
            if let r = pending { writes.append((r, wanted)) }
            location = end
        }
        }
        guard !writes.isEmpty else { return 0 }
        storage.beginEditing()
        for write in writes {
            let attributes = (write.attributes as NSDictionary) as? [NSAttributedString.Key: Any] ?? [:]
            storage.setAttributes(attributes, range: write.range)
        }
        storage.endEditing()
        return writes.count
    }
}

/// A text storage for styling a few lines of a copy of the document (`EditorCoordinator.restyle(lines:)`), okooo5km(十里): it starts
/// with the text and no edit, so attribute fixing (the font fallback for characters a font cannot draw, which scans every character)
/// runs only over what is then written, as in the editor's own storage. A plain `NSTextStorage(string:)` marks the whole text as
/// unfixed, and the first attribute read fixed the whole document, about a millisecond a key on an 1,800-line one.
final class LineStylingStorage: NSTextStorage {
    private let backing: NSMutableAttributedString
    /// The text as one immutable `NSString`, handed out by `string`: the default `mutableString` of an `NSTextStorage` subclass reads
    /// characters through `string`, and `backing.string` bridged a mutable string, a copy of the whole document per call (every
    /// `paragraphRange` or `substring` the styler asked of the copy cost a document copy).
    private var text: NSString

    /// `text` must not change while the storage lives (pass a copy: `storage.mutableString.copy() as! NSString`).
    init(text: NSString) {
        self.text = text
        backing = NSMutableAttributedString(string: text as String)
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) { fatalError("not used") }

    override var string: String { text as String }

    override func attributes(at location: Int, effectiveRange range: NSRangePointer?) -> [NSAttributedString.Key: Any] {
        backing.attributes(at: location, effectiveRange: range)
    }

    override func replaceCharacters(in range: NSRange, with str: String) {
        backing.replaceCharacters(in: range, with: str)
        text = NSString(string: backing.string)
        edited(.editedCharacters, range: range, changeInLength: (str as NSString).length - range.length)
    }

    override func setAttributes(_ attrs: [NSAttributedString.Key: Any]?, range: NSRange) {
        backing.setAttributes(attrs, range: range)
        edited(.editedAttributes, range: range, changeInLength: 0)
    }
}

import Foundation
import Markdown

/// A whole Markdown document as one HTML page, for printing and for export (R4: it depends on the text and the files the text refers to,
/// never on the window).
///
/// It works in two pure steps with the app's file and diagram work between them: ``prepare(_:options:)`` turns the text into a sanitised
/// body and lists the images and diagrams the app must resolve; ``assemble(_:images:diagrams:math:)`` swaps those in and wraps the result in
/// the print page.
public enum DocumentHTML {
    /// Where the page is going. `print` is the paginated path (Print… and Export as PDF…): every `<details>` is open and the style has no
    /// column of its own. `screen` is the HTML file read in a browser.
    public enum Target: Sendable {
        case screen, print
    }

    public struct Options: Sendable {
        public var target: Target
        /// The document's display name, used for the page title when the document has no heading.
        public var documentName: String
        public init(target: Target = .screen, documentName: String = "") {
            self.target = target
            self.documentName = documentName
        }
    }

    /// The first step's result.
    public struct Prepared: Sendable {
        /// The plain title of the first heading, else the document name, else "Untitled".
        public var title: String
        /// Every distinct image source (Markdown images and `<img>`), decoded, in document order, that the output may still use.
        public var imageSources: [String]
        /// The source of each Mermaid diagram, in document order.
        public var diagrams: [String]
        /// Every formula, in document order: the analyzer's records, as the app must typeset them (R7, R25).
        public var math: [MathSlot] = []
        var body: String
        var target: Target
    }

    // MARK: Step 1

    /// Markdown to a sanitised body with one slot per diagram. Pure, and safe to run off the main thread.
    public static func prepare(_ text: String, options: Options) -> Prepared {
        // The editor's own headings, so that an `id` is the very slug the editor resolves a `#fragment` with (R12). Footnote ids are
        // reserved: a heading whose slug would be one takes a suffix instead (footnotes spec R15).
        let analysis = MarkdownAnalyzer.analyze(text)
        let footnotes = analysis.footnotes
        let ids = HeadingAnchor.anchors(for: analysis.headings, reserved: footnotes.reservedIDs)
        let attributes = analysis.headings.map { h in
            DocumentRenderer.ExportHeadingAttributes(classes: h.classes.filter { !PrintStyle.isReservedClass($0) }, strip: h.attributeLength)
        }

        // The analyzer's footnotes and formulas, applied to the text in one pass: front matter cut, definitions blank, other `[^x]:` lines
        // protected from cmark's link reference rule, references replaced by sentinels the renderer turns into links (see
        // `Footnotes.exportText`), and each formula outside a note replaced by its slot. A formula in a numbered note is a slot in that
        // note's Markdown. Slotting the formulas in the same rewrite keeps their U+E003/U+E004 (the document's own become U+FFFD), and
        // the analyzer never takes a formula's content for a reference or a definition, so neither does the export.
        let math = MathExport.exported(text, math: analysis.math, table: footnotes)
        // Every shortcode the editor shows as an emoji becomes that emoji in the same pass (E5, plan D3): the export takes the editor's
        // decision instead of making its own (none is inside a formula: the analyzer protects formulas from the inline extensions).
        let markdown = Footnotes.exportText(text, table: footnotes, emoji: analysis.emoji, replacements: math.body)

        // Smart punctuation off: the text is shown as typed (the editor's own parse turns it on because only ranges are used there).
        // Through `TableTails`, as the editor's analysis is: a table ends at its last row, and the renderer reads the text that was parsed.
        let parsed = TableTails.parse(markdown, options: [.disableSmartOpts])
        let renderer = DocumentRenderer(headingIDs: ids, headingAttributes: attributes, tocRows: TableOfContents(headings: analysis.headings).rows,
                                        source: SourceText(parsed.text), ledger: FootnoteLedger(footnotes), math: math.slots,
                                        splitLines: parsed.split)
        renderer.render(parsed.document)
        renderer.renderNotes(footnotes, emoji: analysis.emoji) {
            Footnotes.exportMarkdown(of: $0, table: footnotes, emoji: analysis.emoji, replacements: math.notes[$0.number] ?? [])
        }

        let scanned = HTMLSanitizer.scan(renderer.html, openDetails: options.target == .print, allowImageSource: LinkPolicy.isCandidateImageSource)
        let body = scanned.html.replacingOccurrences(of: DocumentRenderer.boundary, with: "")

        var title = analysis.headings.first?.plainTitle ?? ""
        if title.isEmpty { title = OutputNaming.baseName(of: options.documentName) }
        return Prepared(title: title, imageSources: scanned.imageSources, diagrams: renderer.diagrams, math: math.slots, body: body,
                        target: options.target)
    }
}

/// Names for the files an output is saved as (R24).
public enum OutputNaming {
    private static let extensions = [".md", ".markdown", ".txt"]

    /// The document's display name without its Markdown extension; "Untitled" if nothing is left.
    public static func baseName(of displayName: String) -> String {
        var name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let ext = extensions.first(where: { name.lowercased().hasSuffix($0) }) { name = String(name.dropLast(ext.count)) }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Untitled" : name
    }
}

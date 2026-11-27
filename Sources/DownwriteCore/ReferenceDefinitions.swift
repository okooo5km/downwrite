import Foundation
import Markdown

/// The link reference definitions of a document, written so that a window of it can be parsed against them (2026-11-28-perf, K2
/// item 4b), okooo5km(十里).
///
/// cmark resolves `[x]`, `[x][y]` and `[x][]` against the definitions of the whole document, wherever they are: which labels are
/// defined (compared case-folded, whitespace collapsed) and, for the destination a link records, the first definition of each. The
/// analysis records nothing else of a definition (no title, no record of its own). So a window parsed with one definition per
/// defined label appended after it, giving that label's destination, resolves every link exactly as the document does, as long as
/// the window itself holds no definition (`IncrementalAnalysis` checks the old and the new window for `]:`).
///
/// `block(walkedText:)` finds the definitions without trusting a hand-written definition parser: every `[label]:` in the text the
/// walk parsed names a candidate label; ONE extra parse of that text with each candidate written as a lone `[label]` paragraph in
/// front asks cmark itself which are defined and to what (a defined label is a paragraph holding exactly one link). The definitions
/// are then written in one canonical form (`[label]: <destination>`, every ASCII punctuation character of the destination
/// backslash-escaped, so cmark reads it back unchanged, entities included), and that block is checked by parsing it in front of the
/// same probes: every probe must resolve as it did against the document. Anything that does not come out exactly (a label over two
/// lines of a quote, a probe that is not one paragraph) gives nil, and the document is analysed in full as before.
enum ReferenceDefinitions {
    /// The canonical definitions block (ends with a line break; empty when nothing is defined), or nil when it cannot be made exactly.
    static func block(walkedText: String) -> String? {
        let labels = candidateLabels(Array(walkedText.utf16))
        guard !labels.isEmpty else { return "" }
        guard let resolved = resolve(labels, before: walkedText) else { return nil }
        var out = ""
        for (label, destination) in zip(labels, resolved) {
            guard let d = destination else { continue }
            out += "[" + label + "]: <" + escaped(d) + ">\n"
        }
        // The check: the block alone resolves every probe as the document did.
        guard let again = resolve(labels, before: out), again == resolved else { return nil }
        return out
    }

    /// Every label in front of a `]:` (unescaped brackets, at most 999 characters, not a footnote's `^`), each once, in text order.
    static func candidateLabels(_ u: [UInt16]) -> [String] {
        var seen = Set<[UInt16]>()
        var out: [String] = []
        func escapedAt(_ i: Int) -> Bool {
            var n = 0, j = i - 1
            while j >= 0, u[j] == 92 { n += 1; j -= 1 }
            return n % 2 == 1
        }
        for i in 0..<max(0, u.count - 1) {
            guard u[i] == 93, u[i + 1] == 58, !escapedAt(i) else { continue }
            var j = i - 1
            var ok = false
            while j >= 0, i - j <= 1000 {
                if u[j] == 93, !escapedAt(j) { break }              // (an unescaped `]` inside: no label)
                if u[j] == 91, !escapedAt(j) { ok = true; break }
                j -= 1
            }
            guard ok else { continue }
            let label = Array(u[(j + 1)..<i])
            guard !label.isEmpty, label.first != 94, label.contains(where: { $0 != 32 && $0 != 9 && $0 != 10 && $0 != 13 }),
                  seen.insert(label).inserted else { continue }
            out.append(String(decoding: label, as: UTF16.self))
        }
        return out
    }

    /// For each label, the destination `[label]` resolves to when parsed in front of `text` (nil: not defined); nil when a probe is
    /// not read as one paragraph of its own.
    private static func resolve(_ labels: [String], before text: String) -> [String?]? {
        var probe = ""
        for l in labels { probe += "[" + l + "]\n\n" }
        let document = Document(parsing: probe + text, options: [.disableSmartOpts])
        guard document.childCount >= labels.count else { return nil }
        var out: [String?] = []
        for (k, child) in document.children.prefix(labels.count).enumerated() {
            guard let p = child as? Paragraph, let r = p.range, r.lowerBound.line == 2 * k + 1 else { return nil }
            if p.childCount == 1, let link = p.child(at: 0) as? Link { out.append(link.destination ?? "") }
            else if p.children.allSatisfy({ $0 is Text }) { out.append(nil) }
            else { return nil }
        }
        return out
    }

    /// `s` with every ASCII punctuation character backslash-escaped (inside `<…>`, cmark reads it back as `s`).
    static func escaped(_ s: String) -> String {
        var out = ""
        for c in s.unicodeScalars {
            if asciiPunctuation.contains(c) { out += "\\" }
            out.unicodeScalars.append(c)
        }
        return out
    }

    /// CommonMark's ASCII punctuation, every one of which a backslash escapes.
    private static let asciiPunctuation = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".unicodeScalars)
}

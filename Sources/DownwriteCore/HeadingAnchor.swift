import Foundation

/// The name a heading goes by in a `#fragment` link. The editor resolves `[jump](#some-heading)` with it, and the exported HTML gives
/// every heading the same name as its `id`, so a link that works in the editor works in the file.
public enum HeadingAnchor {
    /// The slug of a heading's title (`HeadingInfo.title`, the inline source as typed): lower-cased, letters, marks, digits, spaces and
    /// hyphens kept, everything else dropped, then each space becomes a hyphen. Nothing is trimmed or collapsed.
    public static func slug(_ title: String) -> String {
        let lowered = title.lowercased()
        let allowed = lowered.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "-" }
        return String(String.UnicodeScalarView(allowed)).replacingOccurrences(of: " ", with: "-")
    }

    /// The `id` for each heading, from the headings' slugs in document order. The first heading with a slug keeps it (the editor resolves
    /// a fragment to the first match); a later heading that would repeat an id takes `-1`, `-2` … after it. A suffix never lands on a slug
    /// that some heading in the document has by its own title, so a heading called "Foo 1" keeps `foo-1` and `#foo-1` goes where the editor
    /// sends it, whatever order the headings come in. A heading with an empty slug has no id and takes no part. An id in `reserved` (the
    /// export's footnote ids) is never given: a heading whose slug is one takes the next free suffix.
    public static func unique(_ slugs: [String], reserved: Set<String> = []) -> [String?] {
        let natural = Set(slugs.filter { !$0.isEmpty })
        var used = reserved
        var nextSuffix: [String: Int] = [:]
        return slugs.map { slug in
            guard !slug.isEmpty else { return nil }
            if used.insert(slug).inserted { return slug }
            var n = nextSuffix[slug, default: 1]
            while natural.contains("\(slug)-\(n)") || used.contains("\(slug)-\(n)") { n += 1 }
            let id = "\(slug)-\(n)"
            used.insert(id)
            nextSuffix[slug] = n + 1
            return id
        }
    }

    /// The anchor of each heading of a document (R9): its explicit id (`{#id}`) if it has one, else its slug. Explicit ids are claimed
    /// first, in document order: the first heading with an id keeps it, a repeat takes `-1`, `-2` … after it. Then each heading without
    /// an id takes its slug the way `unique` does, so a slug that equals any id in the document is suffixed too. A suffix never lands
    /// on an explicit id or on a slug that some other heading has by its own title. An anchor in `reserved` (the export's footnote ids) is
    /// never given: a heading whose id or slug is one takes the next free suffix. Without any explicit id this is `unique` of the slugs.
    public static func anchors(for headings: [HeadingInfo], reserved claimedElsewhere: Set<String> = []) -> [String?] {
        let explicit = headings.map { $0.id.flatMap { $0.isEmpty ? nil : $0 } }
        let slugs = headings.indices.map { explicit[$0] == nil ? slug(headings[$0].title) : "" }
        var reserved = Set(slugs.filter { !$0.isEmpty })
        reserved.formUnion(explicit.compactMap { $0 })
        reserved.formUnion(claimedElsewhere)
        var used = claimedElsewhere
        var nextSuffix: [String: Int] = [:]
        func claim(_ name: String) -> String {
            if used.insert(name).inserted { return name }
            var n = nextSuffix[name, default: 1]
            while reserved.contains("\(name)-\(n)") || used.contains("\(name)-\(n)") { n += 1 }
            let anchor = "\(name)-\(n)"
            used.insert(anchor)
            nextSuffix[name] = n + 1
            return anchor
        }
        var out = [String?](repeating: nil, count: headings.count)
        for i in headings.indices { if let id = explicit[i] { out[i] = claim(id) } }
        for i in headings.indices where explicit[i] == nil && !slugs[i].isEmpty { out[i] = claim(slugs[i]) }
        return out
    }

    /// The heading a `#fragment` link goes to: the first whose anchor is exactly `fragment`, failing that the first whose anchor is
    /// `fragment` lower-cased (the editor's case-insensitive reading of a slug).
    public static func resolve(_ fragment: String, in anchors: [String?]) -> Int? {
        guard !fragment.isEmpty else { return nil }
        if let i = anchors.firstIndex(where: { $0 == fragment }) { return i }
        let lowered = fragment.lowercased()
        return anchors.firstIndex { $0 == lowered }
    }
}

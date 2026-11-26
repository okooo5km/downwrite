import XCTest
@testable import DownwriteCore

final class HeadingAnchorTests: XCTestCase {
    /// The editor's slug exactly as it was before it moved to Core (`EditorCoordinator.slug`). The moved function must agree with it on
    /// every title, because a `#fragment` link that works in the editor has to work in the exported file (R12, R29).
    private func slugBeforeTheMove(_ title: String) -> String {
        let lowered = title.lowercased()
        let allowed = lowered.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "-" }
        return String(String.UnicodeScalarView(allowed)).replacingOccurrences(of: " ", with: "-")
    }

    // MARK: slug

    func testSlugOfTypicalTitles() {
        let table: [(String, String)] = [
            ("Hello, World! 2", "hello-world-2"),
            ("Introduction", "introduction"),
            ("2024 Plan", "2024-plan"),
            ("Already-hyphenated title", "already-hyphenated-title"),
            ("Under_score", "underscore"),
            ("C++ & C#", "c--c"),
        ]
        for (title, slug) in table { XCTAssertEqual(HeadingAnchor.slug(title), slug, title) }
    }

    func testSlugKeepsTheInlineSourceTheAnalyzerKeeps() {
        // `HeadingInfo.title` is the heading's inline source, so markers and link syntax are slugged as typed.
        XCTAssertEqual(HeadingAnchor.slug("Reading **this**"), "reading-this")
        XCTAssertEqual(HeadingAnchor.slug("[x](u) title"), "xu-title")
        XCTAssertEqual(HeadingAnchor.slug("`code` and ~~strike~~"), "code-and-strike")
    }

    func testSlugKeepsLettersAndMarksOfOtherScripts() {
        XCTAssertEqual(HeadingAnchor.slug("Café ünïcode"), "café-ünïcode")
        XCTAssertEqual(HeadingAnchor.slug("日本語 heading"), "日本語-heading")
        XCTAssertEqual(HeadingAnchor.slug("e\u{301}tude"), "e\u{301}tude")
        XCTAssertEqual(HeadingAnchor.slug("Emoji 🎉 time"), "emoji--time")
    }

    func testSlugDoesNotTrimOrCollapseSpaces() {
        XCTAssertEqual(HeadingAnchor.slug("a  b"), "a--b")
        XCTAssertEqual(HeadingAnchor.slug("  padded  "), "--padded--")
    }

    func testSlugOfNothingIsEmpty() {
        XCTAssertEqual(HeadingAnchor.slug(""), "")
        XCTAssertEqual(HeadingAnchor.slug("!!! ???"), "-")
        XCTAssertEqual(HeadingAnchor.slug("!!!"), "")
    }

    func testSlugAgreesWithTheEditorsOldFunction() {
        let titles = [
            "Hello, World! 2", "Reading **this**", "[x](u) title", "Café ünïcode", "日本語 heading", "e\u{301}tude", "Emoji 🎉 time",
            "  padded  ", "a  b", "C++ & C#", "Under_score", "", "!!!", "ǅungla Straße", "İstanbul", "Ωmega 5", "tab\there", "new\nline",
            "Ünï-Cödé 1.2.3", "100% sure", "a/b\\c", "<b>html</b> title", "&amp; entity", "ÀÉÎÕÜ", "ⅷ roman", "١٢٣ digits",
        ]
        for t in titles { XCTAssertEqual(HeadingAnchor.slug(t), slugBeforeTheMove(t), t.debugDescription) }
    }

    // MARK: unique

    func testFirstHeadingKeepsTheSlugAndLaterOnesGetSuffixes() {
        XCTAssertEqual(HeadingAnchor.unique(["a", "b", "a", "a"]), ["a", "b", "a-1", "a-2"])
        XCTAssertEqual(HeadingAnchor.unique(["x", "x"]), ["x", "x-1"])
        XCTAssertEqual(HeadingAnchor.unique([]), [])
    }

    func testASuffixNeverCollidesWithALiteralSlug() {
        // "Foo", "Foo", "Foo 1": the heading called "Foo 1" keeps foo-1 (the editor sends #foo-1 there), so the repeat takes foo-2.
        XCTAssertEqual(HeadingAnchor.unique(["foo", "foo", "foo-1"]), ["foo", "foo-2", "foo-1"])
        XCTAssertEqual(HeadingAnchor.unique(["one", "one", "one-1", "one-2"]), ["one", "one-3", "one-1", "one-2"])
        // "Foo 1" first: the later duplicates of "Foo" skip the taken foo-1.
        XCTAssertEqual(HeadingAnchor.unique(["foo-1", "foo", "foo"]), ["foo-1", "foo", "foo-2"])
    }

    func testAnEmptySlugGetsNoIdAndTakesNoPart() {
        XCTAssertEqual(HeadingAnchor.unique(["", "a", "", "a"]), [nil, "a", nil, "a-1"])
    }

    func testIdsAreUniqueAndStartWithTheirSlug() {
        var generator = SystemRandomNumberGenerator()
        let pool = ["a", "b", "a-1", "b-1", "a-1-1", "", "c"]
        for _ in 0..<200 {
            let slugs = (0..<Int.random(in: 0...30, using: &generator)).map { _ in pool.randomElement(using: &generator)! }
            let ids = HeadingAnchor.unique(slugs)
            XCTAssertEqual(ids.count, slugs.count)
            let present = ids.compactMap { $0 }
            XCTAssertEqual(Set(present).count, present.count, "\(slugs) -> \(ids)")
            for (slug, id) in zip(slugs, ids) {
                if slug.isEmpty { XCTAssertNil(id) } else { XCTAssertTrue(id?.hasPrefix(slug) == true, "\(slugs) -> \(ids)") }
            }
            // The first heading with a non-empty slug always keeps it, so the editor's "first heading wins" lookup
            // and the exported file's `#fragment` agree on that heading.
            if let first = slugs.firstIndex(where: { !$0.isEmpty }) { XCTAssertEqual(ids[first], slugs[first], "\(slugs) -> \(ids)") }
        }
    }

    // MARK: anchors (explicit ids) and resolve

    private func heading(_ title: String, id: String? = nil) -> HeadingInfo {
        HeadingInfo(level: 1, title: title, range: NSRange(location: 0, length: 0), id: id)
    }

    private func anchors(_ spec: [(String, String?)]) -> [String?] {
        HeadingAnchor.anchors(for: spec.map { heading($0.0, id: $0.1) })
    }

    func testWithoutExplicitIdsAnchorsAreExactlyUnique() {
        // Every input of the `unique` tests above, and random ones.
        var inputs: [[String]] = [["a", "b", "a", "a"], ["x", "x"], [], ["foo", "foo", "foo-1"], ["one", "one", "one-1", "one-2"],
                                  ["foo-1", "foo", "foo"], ["", "a", "", "a"]]
        let pool = ["a", "b", "a-1", "b-1", "a-1-1", "", "c"]
        for _ in 0..<200 { inputs.append((0..<Int.random(in: 0...30)).map { _ in pool.randomElement()! }) }
        for slugs in inputs {
            let headings = slugs.map { heading($0) }
            XCTAssertEqual(HeadingAnchor.anchors(for: headings), HeadingAnchor.unique(headings.map { HeadingAnchor.slug($0.title) }), "\(slugs)")
        }
    }

    func testAnExplicitIdIsTheAnchor() {
        XCTAssertEqual(anchors([("Install", "setup")]), ["setup"])
        XCTAssertEqual(anchors([("Install", nil), ("Other", "x")]), ["install", "x"])
        XCTAssertEqual(anchors([("!!!", "kept")]), ["kept"])
    }

    func testAnExplicitIdIsClaimedBeforeAnyEarlierSlug() {
        // `# Intro` then `# Other {#intro}`: `#intro` goes to the second; the first becomes intro-1.
        XCTAssertEqual(anchors([("Intro", nil), ("Other", "intro")]), ["intro-1", "intro"])
        XCTAssertEqual(anchors([("Intro", nil), ("Intro", nil), ("Other", "intro")]), ["intro-1", "intro-2", "intro"])
    }

    func testARepeatedExplicitIdKeepsItsFirstHeading() {
        XCTAssertEqual(anchors([("A", "x"), ("B", "x"), ("C", "x")]), ["x", "x-1", "x-2"])
        // A suffix never lands on an id that a later heading claims.
        XCTAssertEqual(anchors([("A", "x"), ("B", "x"), ("C", "x-1")]), ["x", "x-2", "x-1"])
    }

    func testASlugSuffixAvoidsExplicitIds() {
        XCTAssertEqual(anchors([("Foo", nil), ("Foo", nil), ("Bar", "foo-1")]), ["foo", "foo-2", "foo-1"])
    }

    func testResolveGoesToTheExactAnchorThenTheLowerCasedOne() {
        let list: [String?] = ["intro", nil, "Setup", "setup", "intro-1"]
        XCTAssertEqual(HeadingAnchor.resolve("intro", in: list), 0)
        XCTAssertEqual(HeadingAnchor.resolve("Setup", in: list), 2)
        XCTAssertEqual(HeadingAnchor.resolve("setup", in: list), 3)
        XCTAssertEqual(HeadingAnchor.resolve("SETUP", in: list), 3)
        XCTAssertEqual(HeadingAnchor.resolve("Intro", in: list), 0)
        XCTAssertEqual(HeadingAnchor.resolve("intro-1", in: list), 4)
        XCTAssertNil(HeadingAnchor.resolve("missing", in: list))
        XCTAssertNil(HeadingAnchor.resolve("", in: list))
    }
}

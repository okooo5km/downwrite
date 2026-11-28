import XCTest
@testable import DownwriteCore

/// Which grid a table keeps across an edit (`TableMatching`, 2026-11-28-everyday-ops E3b). okooo5km(十里)
final class TableMatchingTests: XCTestCase {
    private func model(_ id: String) -> TableModel { TableModel(rows: [["head"], [id]], alignments: [.none]) }
    private static let length = 20

    /// Tables `ids`, each 20 units long, 100 units apart from 100 on.
    private func old(_ ids: [String], known: Bool = true) -> [TableMatching.Old] {
        ids.enumerated().map { TableMatching.Old(model: model($1), range: known ? NSRange(location: 100 + 100 * $0, length: Self.length) : nil) }
    }

    private func new(_ tables: [(String, Int)]) -> [TableMatching.New] { tables.map { TableMatching.New(model: model($0.0), location: $0.1) } }
    private func new(_ ids: [String]) -> [TableMatching.New] { new(ids.enumerated().map { ($1, 100 + 100 * $0) }) }
    private let same = TableMatching.Edit(range: NSRange(location: 0, length: 0), newLength: 0)

    func testUnitsNotCanonicalEquivalence() {
        let nfc = TableModel(rows: [["caf\u{E9}"], ["x"]], alignments: [.left]), nfd = TableModel(rows: [["cafe\u{301}"], ["x"]], alignments: [.left])
        XCTAssertEqual(nfc, nfd, "equal as Strings")
        XCTAssertFalse(nfc.hasSameUnits(as: nfd))
        XCTAssertTrue(nfc.hasSameUnits(as: TableModel(rows: [["caf\u{E9}"], ["x"]], alignments: [.left])))
        XCTAssertEqual(nfc.unitsHash, TableModel(rows: [["caf\u{E9}"], ["x"]], alignments: [.left]).unitsHash)
        XCTAssertNotEqual(nfc.unitsHash, nfd.unitsHash)
        XCTAssertFalse(nfc.hasSameUnits(as: TableModel(rows: [["caf\u{E9}"], ["x"]], alignments: [.right])), "alignments count")
        XCTAssertFalse(model("ab").hasSameUnits(as: TableModel(rows: [["head"], ["a"], ["b"]], alignments: [.none])), "the shape counts")
        XCTAssertFalse(TableModel(rows: [["ab", "c"]], alignments: [.none, .none]).hasSameUnits(as: TableModel(rows: [["a", "bc"]], alignments: [.none, .none])))
        // An NFD table is not the NFC table's grid, even at the same place.
        let o = [TableMatching.Old(model: nfc, range: NSRange(location: 10, length: 20))]
        XCTAssertEqual(TableMatching.match(old: o, new: [.init(model: nfc, location: 10)], edit: same), [0])
        XCTAssertEqual(TableMatching.match(old: o, new: [.init(model: nfd, location: 10)], edit: same), [0], "edited in place: it keeps its grid, and is measured")
    }

    func testNothingEditedKeepsEveryGrid() {
        XCTAssertEqual(TableMatching.match(old: old(["a", "b", "a", "a"]), new: new(["a", "b", "a", "a"]), edit: same), [0, 1, 2, 3])
        XCTAssertEqual(TableMatching.match(old: [], new: new(["a"]), edit: same), [nil])
        XCTAssertEqual(TableMatching.match(old: old(["a"]), new: [], edit: same), [])
    }

    func testTextAddedOrRemovedAboveMovesEveryGridWithItsTable() {
        let added = TableMatching.Edit(range: NSRange(location: 50, length: 0), newLength: 40)
        XCTAssertEqual(TableMatching.match(old: old(["a", "b", "c"]), new: new([("a", 140), ("b", 240), ("c", 340)]), edit: added), [0, 1, 2])
        // A table pasted between the first and the second.
        let pasted = TableMatching.Edit(range: NSRange(location: 150, length: 0), newLength: 30)
        XCTAssertEqual(TableMatching.match(old: old(["a", "b", "c"]), new: new([("a", 100), ("x", 155), ("b", 230), ("c", 330)]), edit: pasted), [0, nil, 1, 2])
        // And removed again.
        let removed = TableMatching.Edit(range: NSRange(location: 150, length: 30), newLength: 0)
        XCTAssertEqual(TableMatching.match(old: [.init(model: model("a"), range: NSRange(location: 100, length: 20)),
                                                 .init(model: model("x"), range: NSRange(location: 155, length: 20)),
                                                 .init(model: model("b"), range: NSRange(location: 230, length: 20))],
                                           new: new([("a", 100), ("b", 200)]), edit: removed), [0, 2])
    }

    func testTwoTablesWithTheSameCellsPairInOrder() {
        // Text typed between them, above them, below them; with the places and without.
        let between = TableMatching.Edit(range: NSRange(location: 150, length: 0), newLength: 7)
        XCTAssertEqual(TableMatching.match(old: old(["a", "a"]), new: new([("a", 100), ("a", 207)]), edit: between), [0, 1])
        let above = TableMatching.Edit(range: NSRange(location: 0, length: 0), newLength: 7)
        XCTAssertEqual(TableMatching.match(old: old(["a", "a"]), new: new([("a", 107), ("a", 207)]), edit: above), [0, 1])
        XCTAssertEqual(TableMatching.match(old: old(["a", "a"], known: false), new: new(["a", "a"]), edit: nil), [0, 1])
        XCTAssertEqual(TableMatching.match(old: old(["a", "a"]), new: new(["a", "a"]), edit: nil), [0, 1])
        XCTAssertEqual(TableMatching.match(old: old(["a", "b", "a"], known: false), new: new(["a", "a"]), edit: nil), [0, 2])
        XCTAssertEqual(TableMatching.match(old: old(["x", "a", "y", "a", "z"], known: false), new: new(["q", "a", "a", "r"]), edit: nil), [0, 1, 3, 4])
    }

    func testTheSurvivorOfTwoTablesWithTheSameCellsKeepsItsOwnGrid() {
        // The first is deleted (its lines and the text up to the second): the second's grid stays with the second.
        let deleted = TableMatching.Edit(range: NSRange(location: 100, length: 60), newLength: 0)
        XCTAssertEqual(TableMatching.match(old: old(["a", "a"]), new: new([("a", 140)]), edit: deleted), [1])
        // Undone: the survivor's grid is the second table's again, and the first gets a new one.
        let undone = TableMatching.Edit(range: NSRange(location: 100, length: 0), newLength: 60)
        XCTAssertEqual(TableMatching.match(old: [.init(model: model("a"), range: NSRange(location: 140, length: 20))],
                                           new: new([("a", 100), ("a", 200)]), edit: undone), [nil, 0])
        // The second is deleted: the first keeps its grid.
        let second = TableMatching.Edit(range: NSRange(location: 190, length: 40), newLength: 0)
        XCTAssertEqual(TableMatching.match(old: old(["a", "a"]), new: new([("a", 100)]), edit: second), [0])
        // Without the places (back from the source view), one of two is gone: the first grid, in order.
        XCTAssertEqual(TableMatching.match(old: old(["a", "a"], known: false), new: new(["a"]), edit: nil), [0])
    }

    func testATableEditedInPlaceKeepsItsGrid() {
        // A cell of the second table typed in: its range is touched, its cells differ, it keeps grid 1.
        let typed = TableMatching.Edit(range: NSRange(location: 210, length: 0), newLength: 1)
        XCTAssertEqual(TableMatching.match(old: old(["a", "b", "c"]), new: new([("a", 100), ("b2", 200), ("c", 301)]), edit: typed), [0, 1, 2])
        // The same with a twin above it: the twin is not taken for it.
        XCTAssertEqual(TableMatching.match(old: old(["a", "a", "c"]), new: new([("a", 100), ("a2", 200), ("c", 301)]), edit: typed), [0, 1, 2])
        // And when a twin of what it becomes is elsewhere: typed into, "a2" becomes "a", which the first table is.
        XCTAssertEqual(TableMatching.match(old: old(["a", "a2", "c"]), new: new([("a", 100), ("a", 200), ("c", 301)]), edit: typed), [0, 1, 2])
        XCTAssertEqual(TableMatching.match(old: old(["a", "b"], known: false), new: new(["a", "b2"]), edit: nil), [0, 1])
    }

    func testPairsNeverCross() {
        // Tables moved past each other: only pairs that keep the grids in document order.
        XCTAssertEqual(TableMatching.match(old: old(["a", "b", "c"], known: false), new: new(["c", "a", "b"]), edit: nil).compactMap { $0 }.count, 1)
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<2_000 {
            let ids = ["a", "b", "c"]
            let o = (0..<Int.random(in: 0...7, using: &rng)).map { _ in ids.randomElement(using: &rng)! }
            let n = (0..<Int.random(in: 0...7, using: &rng)).map { _ in ids.randomElement(using: &rng)! }
            let known = Bool.random(using: &rng)
            let pairs = TableMatching.match(old: old(o, known: known), new: new(n), edit: known ? same : nil)
            XCTAssertEqual(pairs.count, n.count)
            let taken = pairs.compactMap { $0 }
            XCTAssertEqual(taken, taken.sorted(), "\(o) → \(n): \(pairs)")
            XCTAssertEqual(Set(taken).count, taken.count, "\(o) → \(n): \(pairs)")
            XCTAssertTrue(taken.allSatisfy { o.indices.contains($0) })
            // A grid kept under rule 1 or 2 shows the same cells; the same lists keep every grid.
            if o == n { XCTAssertEqual(pairs, o.indices.map { Optional($0) }) }
        }
    }

    /// The oracle: whole tables are removed and added at random between the others, and every table that was there before keeps
    /// exactly its own grid, however many others have the same cells.
    func testEverySurvivorOfARandomEditKeepsItsOwnGrid() {
        var rng = SystemRandomNumberGenerator()
        for round in 0..<3_000 {
            let ids = ["a", "a", "a", "b", "c"]
            let count = Int.random(in: 1...8, using: &rng)
            let before = (0..<count).map { _ in ids.randomElement(using: &rng)! }
            // One replacement: tables `lo ..< hi` go, `added` come.
            let lo = Int.random(in: 0...count, using: &rng), hi = Int.random(in: lo...count, using: &rng)
            let added = (0..<Int.random(in: 0...3, using: &rng)).map { _ in ids.randomElement(using: &rng)! }
            // Old text: table k at 100 + 100 k, 20 long. The edit replaces from just before table `lo` to just before table `hi`.
            let start = 100 + 100 * lo - 10, end = 100 + 100 * hi - 10
            let edit = TableMatching.Edit(range: NSRange(location: start, length: end - start), newLength: 100 * added.count)
            var tables: [(String, Int)] = [], expected: [Int?] = []
            for k in 0..<lo { tables.append((before[k], 100 + 100 * k)); expected.append(k) }
            for (j, id) in added.enumerated() { tables.append((id, start + 10 + 100 * j)); expected.append(nil) }
            for k in hi..<count { tables.append((before[k], 100 + 100 * k + edit.newLength - edit.range.length)); expected.append(k) }
            let pairs = TableMatching.match(old: old(before), new: new(tables), edit: edit)
            // (An added table may take the grid of a removed one: only the survivors are pinned.)
            for (k, want) in expected.enumerated() where want != nil {
                XCTAssertEqual(pairs[k], want, "round \(round): \(before) minus \(lo)..<\(hi) plus \(added): \(pairs)")
            }
            let taken = pairs.compactMap { $0 }
            XCTAssertEqual(taken, taken.sorted())
            XCTAssertEqual(Set(taken).count, taken.count)
        }
    }

    /// Many different tables in one stretch are matched through the hash, not by comparing each with every other.
    func testAStretchOfManyTablesCostsLittle() {
        let ids = (0..<400).map { "table \($0)" }
        let o = old(ids, known: false), n = new(Array(ids.dropFirst(3)) + ["x", "y", "z"])
        let pairs = TableMatching.match(old: o, new: n, edit: nil)
        XCTAssertEqual(pairs.prefix(397).map { $0 }, (3..<400).map { Optional($0) })
    }
}

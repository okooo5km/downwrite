import Foundation

// okooo5km(十里)

extension TableModel {
    /// Whether two tables have the same shape, alignments and cells as code units. `==` compares the cells as `String`s, which is
    /// canonical equivalence: `é` as U+00E9 and as `e` + U+0301 are equal there and are different lengths in the editor.
    public func hasSameUnits(as other: TableModel) -> Bool {
        guard alignments == other.alignments, rows.count == other.rows.count else { return false }
        for (a, b) in zip(rows, other.rows) {
            guard a.count == b.count else { return false }
            for (x, y) in zip(a, b) where !HighlightCache.sameUnits(x, y) { return false }
        }
        return true
    }

    /// A hash of what `hasSameUnits(as:)` compares: equal for tables with the same units.
    public var unitsHash: Int {
        var hasher = Hasher()
        hasher.combine(alignments.count)
        for a in alignments { hasher.combine(a) }
        hasher.combine(rows.count)
        for row in rows {
            for cell in row {
                var cell = cell
                cell.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
                hasher.combine(0xFF as UInt8)
            }
        }
        return hasher.finalize()
    }
}

/// Which grid a table keeps when the document changes (2026-11-28-everyday-ops, E3b). The editor holds one grid per table, with
/// everything measured for it; pairing grids with tables by their order alone measured every table after a pasted or removed one
/// again, since each then met another table's grid. A table takes, in this order:
///
/// 1. the grid that showed the same table at the place this one comes from: its start, moved through the edit, is this table's start,
///    and its cells are the same units. This needs the edit; it is what tells two tables with the same content apart;
/// 2. between the pairs of 1, in document order: a grid with the same cells (the tables at the start and the end of the stretch
///    first, then the first one left that fits, never crossing a pair already made);
/// 3. between the pairs of 2, in order: a grid left over (the table was edited in place, so it keeps its grid and its keyboard).
///
/// Pairs never cross: the grids stay in document order. Only a pair of 1 or 2 has the same cells, so only those keep their sizes;
/// the caller compares the models again and measures the rest.
public enum TableMatching {
    /// A grid: the table it showed and where that table was in the text before the edit (nil: not known).
    public struct Old {
        public var model: TableModel
        public var range: NSRange?
        public init(model: TableModel, range: NSRange?) { self.model = model; self.range = range }
    }

    /// A table of the new text.
    public struct New {
        public var model: TableModel
        public var location: Int
        public init(model: TableModel, location: Int) { self.model = model; self.location = location }
    }

    /// One replacement: `range` of the old text became `newLength` units.
    public struct Edit: Equatable {
        public var range: NSRange
        public var newLength: Int
        public init(range: NSRange, newLength: Int) { self.range = range; self.newLength = newLength }
    }

    /// For each table of `new`, the index in `old` of the grid it keeps, or nil for a new grid. `edit` nil: the places are not
    /// compared at all (rule 1 is skipped); an edit of no length says the text is the same.
    public static func match(old: [Old], new: [New], edit: Edit?) -> [Int?] {
        var out = [Int?](repeating: nil, count: new.count)
        guard !old.isEmpty, !new.isEmpty else { return out }
        // 1. The same table at the place it comes from. Both lists are in document order and the move is monotone, so one pass.
        var anchors: [(old: Int, new: Int)] = []
        if let edit {
            let delta = edit.newLength - edit.range.length
            var k = 0
            for (i, grid) in old.enumerated() {
                guard let r = grid.range else { continue }
                let moved: Int
                if NSMaxRange(r) <= edit.range.location { moved = r.location }
                else if r.location >= NSMaxRange(edit.range) { moved = r.location + delta }
                else { continue }                               // (the edit touched it)
                while k < new.count, new[k].location < moved { k += 1 }
                guard k < new.count else { break }
                if new[k].location == moved, grid.model.hasSameUnits(as: new[k].model) {
                    anchors.append((i, k))
                    out[k] = i
                    k += 1
                }
            }
        }
        // 2 and 3, in each stretch between two pairs of 1.
        var oldStart = 0, newStart = 0
        for anchor in anchors + [(old.count, new.count)] {
            if anchor.old > oldStart, anchor.new > newStart {
                pair(old, oldStart..<anchor.old, new, newStart..<anchor.new, into: &out)
            }
            oldStart = anchor.old + 1
            newStart = anchor.new + 1
        }
        return out
    }

    /// Rules 2 and 3 for one stretch.
    private static func pair(_ old: [Old], _ oldRange: Range<Int>, _ new: [New], _ newRange: Range<Int>, into out: inout [Int?]) {
        var o = oldRange, n = newRange
        while !o.isEmpty, !n.isEmpty, old[o.lowerBound].model.hasSameUnits(as: new[n.lowerBound].model) {
            out[n.lowerBound] = o.lowerBound
            o = (o.lowerBound + 1)..<o.upperBound; n = (n.lowerBound + 1)..<n.upperBound
        }
        while !o.isEmpty, !n.isEmpty, old[o.upperBound - 1].model.hasSameUnits(as: new[n.upperBound - 1].model) {
            out[n.upperBound - 1] = o.upperBound - 1
            o = o.lowerBound..<(o.upperBound - 1); n = n.lowerBound..<(n.upperBound - 1)
        }
        guard !o.isEmpty, !n.isEmpty else { return }
        // The middle: the first grid left with the same cells, never before one already taken. Looked up by hash, so a stretch of
        // many different tables costs one hash each, not a comparison with every other.
        var byHash: [Int: [Int]] = [:]
        for i in o { byHash[old[i].model.unitsHash, default: []].append(i) }
        var cursor = o.lowerBound
        var pairs: [(old: Int, new: Int)] = []
        for k in n {
            guard let candidates = byHash[new[k].model.unitsHash] else { continue }
            if let i = candidates.first(where: { $0 >= cursor && old[$0].model.hasSameUnits(as: new[k].model) }) {
                out[k] = i
                pairs.append((i, k))
                cursor = i + 1
            }
        }
        // 3. What is left between those pairs, in order.
        var oi = o.lowerBound, ni = n.lowerBound
        for p in pairs + [(o.upperBound, n.upperBound)] {
            while oi < p.old, ni < p.new { out[ni] = oi; oi += 1; ni += 1 }
            oi = p.old + 1
            ni = p.new + 1
        }
    }
}

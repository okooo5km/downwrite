import Foundation

// The layout behind `elkLayoutSync` (ElkToDagre.swift), plan D2 step 3.
//
// dagre places the nodes and reserves room for edge labels; everything after that
// is ours and drawn in upstream's style: orthogonal polylines with sharp corners,
// label pills on the edge, subgraph boxes with a 28 pt header band.
//
//  1. A subgraph whose `direction` differs from its parent's is laid out first on
//     its own and enters its parent as one fixed-size box (what upstream 0.1.1 did).
//  2. dagre lays out the rest as one compound graph. An edge to a container is
//     ranked through one of its leaves (the first for edges in, the last for edges
//     out) but drawn to the container's border.
//  3. Containers get their box from their content plus padding (44 pt top), and
//     space is inserted along one axis wherever a container would overlap or crowd
//     anything outside it (`separateContainers`). Inserting space at a coordinate
//     moves everything beyond it by the same amount, so nothing that was apart
//     comes together.
//  4. Every edge is routed in a frame where ranks run downwards: it leaves its upper
//     end on the bottom side, passes the dagre dummy points rank by rank and enters
//     its lower end on the top side. Ports are spread along a side when several
//     edges share it. Between two ranks an edge that changes column makes one
//     horizontal jog; its height is chosen among all heights in the gap by cost
//     (no node, no header band, no container the edge has no business in, no other
//     jog closer than 8 pt, few crossings), and where a gap has no room, room is
//     inserted.
//  5. A route that still breaks a rule, and the inner part of an edge into a
//     direction-override box, are found by an orthogonal shortest-path search
//     around the obstacles (`DLMaze`).
//
// Determinism (R2): arrays in model order everywhere; dictionaries only for lookups.

// MARK: - Geometry

struct DLPoint: Equatable {
    var x: Double
    var y: Double
}

struct DLRect {
    var x: Double, y: Double, w: Double, h: Double
    var minX: Double { x }
    var minY: Double { y }
    var maxX: Double { x + w }
    var maxY: Double { y + h }
    var midX: Double { x + w / 2 }
    var midY: Double { y + h / 2 }

    init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }

    init(center c: DLPoint, w: Double, h: Double) {
        self.init(x: c.x - w / 2, y: c.y - h / 2, w: w, h: h)
    }

    func inset(_ d: Double) -> DLRect { DLRect(x: x + d, y: y + d, w: w - 2 * d, h: h - 2 * d) }

    func intersects(_ o: DLRect) -> Bool {
        x < o.maxX && o.x < maxX && y < o.maxY && o.y < maxY
    }

    func contains(_ p: DLPoint) -> Bool { p.x >= x && p.x <= maxX && p.y >= y && p.y <= maxY }
    func strictlyContains(_ p: DLPoint) -> Bool { p.x > x && p.x < maxX && p.y > y && p.y < maxY }

    func union(_ o: DLRect) -> DLRect {
        let x0 = min(x, o.x), y0 = min(y, o.y)
        return DLRect(x: x0, y: y0, w: max(maxX, o.maxX) - x0, h: max(maxY, o.maxY) - y0)
    }

    /// An axis-aligned segment passes through the interior (both ways open).
    func crossedBy(_ a: DLPoint, _ b: DLPoint) -> Bool {
        guard w > 0, h > 0 else { return false }
        if abs(a.y - b.y) < 1e-6 {
            guard a.y > y, a.y < maxY else { return false }
            return min(max(a.x, b.x), maxX) - max(min(a.x, b.x), x) > 1e-6
        }
        if abs(a.x - b.x) < 1e-6 {
            guard a.x > x, a.x < maxX else { return false }
            return min(max(a.y, b.y), maxY) - max(min(a.y, b.y), y) > 1e-6
        }
        // Diagonal (never produced on purpose): sample.
        for k in 1..<16 {
            let t = Double(k) / 16
            if strictlyContains(DLPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) { return true }
        }
        return false
    }
}

struct DLPad {
    var top = 0.0, left = 0.0, bottom = 0.0, right = 0.0
}

/// The four layout directions. The routing frame ("N") always runs ranks downwards.
enum DLFlow {
    case down, up, right, left

    func toN(_ p: DLPoint) -> DLPoint {
        switch self {
        case .down: return p
        case .up: return DLPoint(x: p.x, y: -p.y)
        case .right: return DLPoint(x: p.y, y: p.x)
        case .left: return DLPoint(x: p.y, y: -p.x)
        }
    }

    func fromN(_ p: DLPoint) -> DLPoint {
        switch self {
        case .down: return p
        case .up: return DLPoint(x: p.x, y: -p.y)
        case .right: return DLPoint(x: p.y, y: p.x)
        case .left: return DLPoint(x: -p.y, y: p.x)
        }
    }

    private func rect(_ r: DLRect, _ f: (DLPoint) -> DLPoint) -> DLRect {
        let a = f(DLPoint(x: r.minX, y: r.minY)), b = f(DLPoint(x: r.maxX, y: r.maxY))
        return DLRect(x: min(a.x, b.x), y: min(a.y, b.y), w: abs(a.x - b.x), h: abs(a.y - b.y))
    }

    func toN(_ r: DLRect) -> DLRect { rect(r, toN) }
    func fromN(_ r: DLRect) -> DLRect { rect(r, fromN) }

    /// Real-frame padding expressed on the routing frame's sides.
    func padN(_ p: DLPad) -> DLPad {
        switch self {
        case .down: return p
        case .up: return DLPad(top: p.bottom, left: p.left, bottom: p.top, right: p.right)
        case .right: return DLPad(top: p.left, left: p.top, bottom: p.right, right: p.bottom)
        case .left: return DLPad(top: p.right, left: p.top, bottom: p.left, right: p.bottom)
        }
    }

    /// The real header band (a horizontal strip) is horizontal in the routing frame.
    var headerIsHorizontalInN: Bool { self == .down || self == .up }
}

// MARK: - Problem and result

enum DLLabelMode { case none, onEdge, beside }

struct DLLeafSpec {
    var id: String
    var w: Double
    var h: Double
    /// For a direction-override box: the width of its header title.
    var title: Double? = nil
}

struct DLClusterSpec {
    var id: String
    var parent: String?
    var pad: DLPad
    var titleWidth: Double
    var flow: DLFlow?
}

struct DLEdgeSpec {
    var id: String
    var source: String
    var target: String
    var labelW: Double
    var labelH: Double
    var mode: DLLabelMode
    /// For an edge into or out of a direction-override box: where the member it
    /// really ends at sits inside the box (box-relative, real frame).
    var sourceAnchor: DLPoint? = nil
    var targetAnchor: DLPoint? = nil
}

struct DLProblem {
    var flow: DLFlow
    var nodesep: Double
    var ranksep: Double
    var edgesep: Double
    var leaves: [DLLeafSpec]
    var clusters: [DLClusterSpec]
    var leafParent: [String: String]
    var edges: [DLEdgeSpec]
}

/// Absolute positions in the real frame.
struct DLResult {
    var boxes: [String: DLRect] = [:]
    var routes: [String: [DLPoint]] = [:]
    var labels: [String: DLPoint] = [:]
}

let dlHeaderHeight = 28.0

// MARK: - Solve (direction overrides)

func dlSolve(_ p: DLProblem) throws -> DLResult {
    let clusterByID = Dictionary(p.clusters.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    func effectiveFlow(_ id: String?) -> DLFlow {
        guard let id, let c = clusterByID[id] else { return p.flow }
        return c.flow ?? effectiveFlow(c.parent)
    }
    func ancestors(_ id: String) -> [String] {
        var out: [String] = []
        var cur = clusterByID[id]?.parent
        while let c = cur, out.count < 64 { out.append(c); cur = clusterByID[c]?.parent }
        return out
    }
    func isOverride(_ c: DLClusterSpec) -> Bool {
        guard let f = c.flow else { return false }
        return f != effectiveFlow(c.parent)
    }
    // Top-most overrides only; nested ones are handled by the recursive solve.
    let overrides = p.clusters.filter { c in isOverride(c) && !ancestors(c.id).contains { a in clusterByID[a].map(isOverride) ?? false } }
    guard !overrides.isEmpty else { return try dlLayoutFlat(p) }

    // Which top-most override box an id is inside (nil: outside all).
    var ownerBlock: [String: String] = [:]
    for leaf in p.leaves {
        let chain = [p.leafParent[leaf.id]].compactMap { $0 } + (p.leafParent[leaf.id].map(ancestors) ?? [])
        if let b = chain.first(where: { id in overrides.contains { $0.id == id } }) { ownerBlock[leaf.id] = b }
    }
    for c in p.clusters {
        if let b = ancestors(c.id).first(where: { id in overrides.contains { $0.id == id } }) { ownerBlock[c.id] = b }
    }

    struct Block { var spec: DLClusterSpec; var size: (w: Double, h: Double); var offset: DLPoint; var inner: DLResult }
    var blocks: [Block] = []
    for c in overrides {
        let leaves = p.leaves.filter { ownerBlock[$0.id] == c.id }
        let clusters = p.clusters.filter { ownerBlock[$0.id] == c.id }.map { cl -> DLClusterSpec in
            var cl = cl
            if cl.parent == c.id { cl.parent = nil }
            return cl
        }
        var leafParent: [String: String] = [:]
        for l in leaves { if let par = p.leafParent[l.id], par != c.id { leafParent[l.id] = par } }
        let edges = p.edges.filter { ownerBlock[$0.source] == c.id && ownerBlock[$0.target] == c.id }
        let sub = DLProblem(flow: c.flow ?? p.flow, nodesep: p.nodesep, ranksep: p.ranksep, edgesep: p.edgesep,
                            leaves: leaves, clusters: clusters, leafParent: leafParent, edges: edges)
        let inner = try dlSolve(sub)
        var bbox: DLRect?
        func add(_ r: DLRect) { bbox = bbox.map { $0.union(r) } ?? r }
        for l in leaves { if let b = inner.boxes[l.id] { add(b) } }
        for cl in clusters { if let b = inner.boxes[cl.id] { add(b) } }
        for e in edges {
            for q in inner.routes[e.id] ?? [] { add(DLRect(x: q.x, y: q.y, w: 0, h: 0)) }
            if let lp = inner.labels[e.id], e.mode != .none { add(DLRect(center: lp, w: e.labelW, h: e.labelH)) }
        }
        let content = bbox ?? DLRect(x: 0, y: 0, w: 60, h: 36)
        let size = (w: content.w + c.pad.left + c.pad.right, h: content.h + c.pad.top + c.pad.bottom)
        blocks.append(Block(spec: c, size: size,
                            offset: DLPoint(x: c.pad.left - content.x, y: c.pad.top - content.y), inner: inner))
    }

    // The parent problem: each block is a leaf.
    var parent = p
    parent.leaves = p.leaves.filter { ownerBlock[$0.id] == nil }
    parent.clusters = p.clusters.filter { c in ownerBlock[c.id] == nil && !overrides.contains { $0.id == c.id } }
    for b in blocks {
        parent.leaves.append(DLLeafSpec(id: b.spec.id, w: b.size.w, h: b.size.h, title: b.spec.titleWidth))
        if let par = b.spec.parent { parent.leafParent[b.spec.id] = par }
    }
    func blockOf(_ id: String) -> Block? {
        guard let owner = ownerBlock[id] else { return nil }
        return blocks.first { $0.spec.id == owner }
    }
    func anchor(_ b: Block, _ id: String) -> DLPoint? {
        guard let box = b.inner.boxes[id] else { return nil }
        return DLPoint(x: box.midX + b.offset.x, y: box.midY + b.offset.y)
    }
    parent.edges = []
    for e in p.edges {
        let sb = blockOf(e.source), tb = blockOf(e.target)
        if let sb, let tb, sb.spec.id == tb.spec.id { continue }
        var m = e
        if let sb { m.source = sb.spec.id; m.sourceAnchor = anchor(sb, e.source) }
        if let tb { m.target = tb.spec.id; m.targetAnchor = anchor(tb, e.target) }
        parent.edges.append(m)
    }
    var result = try dlSolve(parent)

    // Put each block's inner layout in place and continue crossing edges inside it.
    for b in blocks {
        guard let box = result.boxes[b.spec.id] else { continue }
        let dx = box.x + b.offset.x, dy = box.y + b.offset.y
        func move(_ q: DLPoint) -> DLPoint { DLPoint(x: q.x + dx, y: q.y + dy) }
        for (id, r) in b.inner.boxes.sorted(by: { $0.key < $1.key }) {
            result.boxes[id] = DLRect(x: r.x + dx, y: r.y + dy, w: r.w, h: r.h)
        }
        for (id, route) in b.inner.routes.sorted(by: { $0.key < $1.key }) { result.routes[id] = route.map(move) }
        for (id, q) in b.inner.labels.sorted(by: { $0.key < $1.key }) { result.labels[id] = move(q) }
    }
    for e in p.edges {
        guard var route = result.routes[e.id], route.count >= 2 else { continue }
        let sb = blockOf(e.source), tb = blockOf(e.target)
        if let sb, let tb, sb.spec.id == tb.spec.id { continue }
        if let tb, let box = result.boxes[tb.spec.id], let member = result.boxes[e.target] {
            let inner = dlInnerContinuation(border: route[route.count - 1], block: box, member: member,
                                            memberID: e.target, result: result, blockSpec: tb.spec, problem: p)
            route = Array(route.dropLast()) + inner
        }
        if let sb, let box = result.boxes[sb.spec.id], let member = result.boxes[e.source] {
            let inner = dlInnerContinuation(border: route[0], block: box, member: member,
                                            memberID: e.source, result: result, blockSpec: sb.spec, problem: p)
            route = Array(inner.reversed()) + route.dropFirst()
        }
        result.routes[e.id] = dlSimplify(route)
    }
    return result
}

/// From a point on a direction-override box's border to one of its members,
/// avoiding the members it does not end at and every header band.
private func dlInnerContinuation(border: DLPoint, block: DLRect, member: DLRect, memberID: String,
                                 result: DLResult, blockSpec: DLClusterSpec, problem: DLProblem) -> [DLPoint] {
    var obstacles: [DLRect] = [DLRect(x: block.x - 1, y: block.y - 1, w: block.w + 2, h: dlHeaderHeight + 1)]
    var memberAncestors: Set<String> = []
    var cur = problem.leafParent[memberID]
    while let c = cur, memberAncestors.count < 64 {
        memberAncestors.insert(c)
        cur = problem.clusters.first { $0.id == c }?.parent
    }
    for leaf in problem.leaves where leaf.id != memberID {
        guard let r = result.boxes[leaf.id], block.inset(1).intersects(r) else { continue }
        obstacles.append(r.inset(-6))
    }
    for c in problem.clusters where c.id != blockSpec.id {
        guard let r = result.boxes[c.id], block.inset(1).intersects(r) else { continue }
        if memberAncestors.contains(c.id) {
            obstacles.append(DLRect(x: r.x - 1, y: r.y - 1, w: r.w + 2, h: dlHeaderHeight + 1))
        } else {
            obstacles.append(r.inset(-6))
        }
    }
    obstacles.append(member)  // the goal: reached on its border only
    // Step inside, through the header band when entering from the top.
    var start = border
    var lead: [DLPoint] = [border]
    if abs(border.y - block.minY) < 1 {
        start = DLPoint(x: border.x, y: block.minY + dlHeaderHeight + 8)
    } else if abs(border.y - block.maxY) < 1 {
        start = DLPoint(x: border.x, y: block.maxY - 8)
    } else if abs(border.x - block.minX) < 1 {
        start = DLPoint(x: block.minX + 8, y: border.y)
    } else {
        start = DLPoint(x: block.maxX - 8, y: border.y)
    }
    lead.append(start)
    var goals = dlSideGoals(member)
    if start.x > member.minX + 4, start.x < member.maxX - 4 {
        goals.insert(DLPoint(x: start.x, y: start.y < member.minY ? member.minY : member.maxY), at: 0)
    }
    if start.y > member.minY + 4, start.y < member.maxY - 4 {
        goals.insert(DLPoint(x: start.x < member.minX ? member.minX : member.maxX, y: start.y), at: 0)
    }
    if let path = DLMaze.route(starts: [start], goals: goals, obstacles: obstacles, bounds: block.inset(2)) {
        return dlSimplify(lead + path.dropFirst())
    }
    // Fallback: an L into the member's nearest side.
    let target = DLPoint(x: member.midX, y: start.y < member.minY ? member.minY : member.maxY)
    return dlSimplify(lead + [DLPoint(x: start.x, y: start.y), DLPoint(x: member.midX, y: start.y), target])
}

/// The midpoints of a box's sides, as goals reached from outside.
func dlSideGoals(_ r: DLRect) -> [DLPoint] {
    [DLPoint(x: r.midX, y: r.minY), DLPoint(x: r.midX, y: r.maxY), DLPoint(x: r.minX, y: r.midY), DLPoint(x: r.maxX, y: r.midY)]
}

/// Drops repeated points and the middle of three collinear points.
func dlSimplify(_ points: [DLPoint]) -> [DLPoint] {
    var out: [DLPoint] = []
    for q in points {
        if let last = out.last, abs(last.x - q.x) < 0.01, abs(last.y - q.y) < 0.01 { continue }
        if out.count >= 2 {
            let a = out[out.count - 2], b = out[out.count - 1]
            let collinear = (abs(a.x - b.x) < 0.01 && abs(b.x - q.x) < 0.01) || (abs(a.y - b.y) < 0.01 && abs(b.y - q.y) < 0.01)
            if collinear { out[out.count - 1] = q; continue }
        }
        out.append(q)
    }
    return out
}

// MARK: - Orthogonal shortest path

/// Orthogonal routing on the Hanan grid of the obstacles: shortest length plus a
/// cost per bend. Obstacles are open rectangles (a path may run along a border).
enum DLMaze {
    static func route(starts: [DLPoint], goals: [DLPoint], obstacles: [DLRect], bounds: DLRect,
                      bendCost: Double = 30, maxObstacles: Int = 160) -> [DLPoint]? {
        guard !starts.isEmpty, !goals.isEmpty, obstacles.count <= maxObstacles else { return nil }
        var xs: [Double] = [bounds.minX, bounds.maxX]
        var ys: [Double] = [bounds.minY, bounds.maxY]
        for q in starts + goals { xs.append(q.x); ys.append(q.y) }
        for r in obstacles { xs += [r.minX, r.maxX]; ys += [r.minY, r.maxY] }
        func axis(_ v: [Double], lo: Double, hi: Double) -> [Double] {
            let s = v.filter { $0 >= lo - 0.01 && $0 <= hi + 0.01 }.sorted()
            var u: [Double] = []
            for a in s where u.last.map({ a - $0 > 0.5 }) ?? true { u.append(a) }
            var out: [Double] = []
            for (i, a) in u.enumerated() {
                out.append(a)
                if i + 1 < u.count { out.append((a + u[i + 1]) / 2) }
            }
            return out
        }
        let gx = axis(xs, lo: bounds.minX, hi: bounds.maxX)
        let gy = axis(ys, lo: bounds.minY, hi: bounds.maxY)
        let nx = gx.count, ny = gy.count
        guard nx * ny <= 250_000 else { return nil }
        func blocked(_ q: DLPoint) -> Bool { obstacles.contains { $0.strictlyContains(q) } }
        func segBlocked(_ a: DLPoint, _ b: DLPoint) -> Bool { obstacles.contains { $0.crossedBy(a, b) } }
        // Each cell and each step between neighbours is tested against the obstacles once (step 5: the search asks
        // for the same ones from five direction states and both ways, which made big fallbacks slow); same answers.
        var cellState = [Int8](repeating: -1, count: nx * ny)   // -1 unknown, 0 free, 1 blocked
        var stepState = [Int8](repeating: -1, count: nx * ny * 2)  // [cell * 2]: to the right, [cell * 2 + 1]: down
        func cellBlocked(_ i: Int, _ j: Int) -> Bool {
            let c = j * nx + i
            if cellState[c] < 0 { cellState[c] = blocked(DLPoint(x: gx[i], y: gy[j])) ? 1 : 0 }
            return cellState[c] == 1
        }
        func stepBlocked(_ i: Int, _ j: Int, _ ni: Int, _ nj: Int) -> Bool {
            let (ci, cj) = (min(i, ni), min(j, nj))
            let slot = (cj * nx + ci) * 2 + (nj != j ? 1 : 0)
            if stepState[slot] < 0 {
                stepState[slot] = segBlocked(DLPoint(x: gx[i], y: gy[j]), DLPoint(x: gx[ni], y: gy[nj])) ? 1 : 0
            }
            return stepState[slot] == 1
        }
        func index(_ v: Double, _ g: [Double]) -> Int? {
            var lo = 0, hi = g.count - 1
            while lo <= hi {
                let m = (lo + hi) / 2
                if abs(g[m] - v) < 0.3 { return m }
                if g[m] < v { lo = m + 1 } else { hi = m - 1 }
            }
            return nil
        }
        // State: (cell, direction 0..3 = +x, -x, +y, -y; 4 = none yet).
        let dirs = [(1, 0), (-1, 0), (0, 1), (0, -1)]
        var dist = [Double](repeating: .infinity, count: nx * ny * 5)
        var prev = [Int](repeating: -1, count: nx * ny * 5)
        var heap = DLHeap()
        var goalCells: Set<Int> = []
        for g in goals { if let i = index(g.x, gx), let j = index(g.y, gy) { goalCells.insert(j * nx + i) } }
        for s in starts {
            guard let i = index(s.x, gx), let j = index(s.y, gy), !blocked(s) else { continue }
            let st = (j * nx + i) * 5 + 4
            dist[st] = 0
            heap.push(0, st)
        }
        var found = -1
        while let (d, st) = heap.pop() {
            if d > dist[st] { continue }
            let cell = st / 5, dir = st % 5
            if goalCells.contains(cell) { found = st; break }
            let i = cell % nx, j = cell / nx
            for (k, (dx, dy)) in dirs.enumerated() {
                if dir < 4 {
                    let back = dirs[dir]
                    if back.0 == -dx && back.1 == -dy { continue }
                }
                let ni = i + dx, nj = j + dy
                guard ni >= 0, ni < nx, nj >= 0, nj < ny else { continue }
                let a = DLPoint(x: gx[i], y: gy[j]), b = DLPoint(x: gx[ni], y: gy[nj])
                if cellBlocked(ni, nj) || stepBlocked(i, j, ni, nj) { continue }
                let cost = d + abs(b.x - a.x) + abs(b.y - a.y) + (dir < 4 && dir != k ? bendCost : 0)
                let ns = (nj * nx + ni) * 5 + k
                if cost < dist[ns] - 1e-9 {
                    dist[ns] = cost
                    prev[ns] = st
                    heap.push(cost, ns)
                }
            }
        }
        guard found >= 0 else { return nil }
        var path: [DLPoint] = []
        var st = found
        while st >= 0 {
            let cell = st / 5
            path.append(DLPoint(x: gx[cell % nx], y: gy[cell / nx]))
            st = prev[st]
        }
        return dlSimplify(path.reversed())
    }
}

/// A binary min-heap of (cost, state); ties by state, so the search is deterministic.
struct DLHeap {
    private var items: [(Double, Int)] = []
    private func less(_ a: (Double, Int), _ b: (Double, Int)) -> Bool { a.0 < b.0 || (a.0 == b.0 && a.1 < b.1) }
    mutating func push(_ c: Double, _ s: Int) {
        items.append((c, s))
        var i = items.count - 1
        while i > 0 {
            let p = (i - 1) / 2
            if less(items[i], items[p]) { items.swapAt(i, p); i = p } else { break }
        }
    }
    mutating func pop() -> (Double, Int)? {
        guard !items.isEmpty else { return nil }
        let top = items[0]
        let last = items.removeLast()
        if !items.isEmpty {
            items[0] = last
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var m = i
                if l < items.count, less(items[l], items[m]) { m = l }
                if r < items.count, less(items[r], items[m]) { m = r }
                if m == i { break }
                items.swapAt(i, m); i = m
            }
        }
        return top
    }
}

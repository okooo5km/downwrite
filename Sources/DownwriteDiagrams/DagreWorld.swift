import Foundation

// One flow's layout: dagre, then container spacing, ports and jog routing in the
// routing frame (ranks downwards). See DagreRouting.swift for the overview.

private enum DLEnd: Equatable {
    case leaf(Int)
    case cluster(Int)
}

private struct DLEdgeState {
    var spec: DLEdgeSpec
    var source: DLEnd
    var target: DLEnd
    /// dagre's dummy points (routing frame), source to target.
    var dummies: [DLPoint] = []
    /// Which dummy carries the label (on-edge labels), if any.
    var labelDummy: Int?
    /// Label centre (routing frame).
    var label: DLPoint?
    var labelSize: (w: Double, h: Double) = (0, 0)
    var isSelf: Bool { source == target }
    var skipped = false
}

/// One edge being routed top to bottom in the routing frame.
private struct DLDraft {
    var edge: Int
    var reversed: Bool
    var upper: DLEnd
    var lower: DLEnd
    var way: [DLPoint]
    var labelWay: Int?
    var jogs: [Double?]
    var route: [DLPoint] = []
    var anchorUpper: DLPoint?
    var anchorLower: DLPoint?
}

private struct DLHSeg { var y: Double; var x1: Double; var x2: Double; var owner: Int }
private struct DLVSeg { var x: Double; var y1: Double; var y2: Double; var owner: Int }

func dlLayoutFlat(_ p: DLProblem) throws -> DLResult {
    let world = try DLWorld(p)
    world.separateContainers()
    world.route()
    return world.result()
}

private final class DLWorld {
    let p: DLProblem
    let flow: DLFlow

    // Leaves
    var leafIDs: [String] = []
    var leafBox: [DLRect] = []
    var leafAncestors: [[Int]] = []   // innermost first
    var leafIndex: [String: Int] = [:]

    // Clusters
    var clIDs: [String] = []
    var clParent: [Int?] = []
    var clPad: [DLPad] = []
    var clTitle: [Double] = []
    var clBox: [DLRect] = []
    var clAncestors: [[Int]] = []     // innermost first, excluding itself
    var clIndex: [String: Int] = [:]
    var clOrder: [Int] = []           // children before parents

    var edges: [DLEdgeState] = []

    // Routing state
    var ranks: [(y: Double, half: Double)] = []
    var drafts: [DLDraft] = []
    var placedH: [DLHSeg] = []
    var placedV: [DLVSeg] = []
    var selfRoutes: [Int: [DLPoint]] = [:]
    var extraObstacles: [(rect: DLRect, owner: Int)] = []

    init(_ p: DLProblem) throws {
        self.p = p
        self.flow = p.flow

        for (i, c) in p.clusters.enumerated() {
            clIDs.append(c.id); clIndex[c.id] = i
            clPad.append(p.flow.padN(c.pad)); clTitle.append(c.titleWidth)
        }
        clParent = p.clusters.map { $0.parent.flatMap { clIndex[$0] } }
        clAncestors = clIDs.indices.map { i in
            var out: [Int] = []
            var cur = clParent[i]
            while let c = cur, out.count < 64, !out.contains(c) { out.append(c); cur = clParent[c] }
            return out
        }
        clOrder = clIDs.indices.sorted { clAncestors[$0].count > clAncestors[$1].count || (clAncestors[$0].count == clAncestors[$1].count && $0 < $1) }
        for (i, l) in p.leaves.enumerated() {
            leafIDs.append(l.id); leafIndex[l.id] = i
            var anc: [Int] = []
            if let par = p.leafParent[l.id], let c = clIndex[par] { anc = [c] + clAncestors[c] }
            leafAncestors.append(anc)
        }

        // dagre
        let g = DagreGraph(options: GraphOptions(directed: true, multigraph: true, compound: !clIDs.isEmpty))
        let options = LayoutOptions()
        switch p.flow {
        case .down: options.rankdir = .topBottom
        case .up: options.rankdir = .bottomTop
        case .right: options.rankdir = .leftRight
        case .left: options.rankdir = .rightLeft
        }
        options.nodesep = p.nodesep
        options.ranksep = p.ranksep
        options.edgesep = p.edgesep
        options.acyclicer = .dfs   // dagre-js's default; dagre-swift defaults to greedy
        g.setGraph(options)
        let leafSet = Set(leafIDs)
        // A container with no leaf anywhere inside is not given to dagre.
        var clHasLeaf = [Bool](repeating: false, count: clIDs.count)
        for anc in leafAncestors { for c in anc { clHasLeaf[c] = true } }
        for (i, id) in clIDs.enumerated() where clHasLeaf[i] { g.setNode(id, label: DagreNodeLabel(width: 0, height: 0)) }
        // Leaves go to dagre in the order the source first mentions them in an edge (then the
        // rest), so its depth-first cycle breaking reverses the edges a reader would: the
        // flowchart writer lists the nodes outside subgraphs first, which is not reading order.
        var order: [Int] = []
        var seen = Set<Int>()
        func mention(_ id: String) {
            var ids = [id]
            if let c = clIndex[id] { ids = leafIDs.indices.filter { leafAncestors[$0].contains(c) }.map { leafIDs[$0] } }
            for x in ids { if let i = leafIndex[x], seen.insert(i).inserted { order.append(i) } }
        }
        // The writers name edges `e<i>` after their place in the source, but list a subgraph's
        // edges before the ones outside it: read them in source order.
        func sourceIndex(_ id: String) -> Int { Int(id.dropFirst().prefix { $0.isNumber }) ?? Int.max }
        let reading = p.edges.indices.sorted { (sourceIndex(p.edges[$0].id), $0) < (sourceIndex(p.edges[$1].id), $1) }
        for k in reading { mention(p.edges[k].source); mention(p.edges[k].target) }
        for i in leafIDs.indices where seen.insert(i).inserted { order.append(i) }
        for i in order { let l = p.leaves[i]; g.setNode(l.id, label: DagreNodeLabel(width: l.w, height: l.h)) }
        for (i, id) in clIDs.enumerated() where clHasLeaf[i] {
            if let par = clParent[i] { _ = try? g.setParent(id, parent: clIDs[par]) }
        }
        for l in p.leaves {
            if let par = p.leafParent[l.id], clIndex[par] != nil { _ = try? g.setParent(l.id, parent: par) }
        }

        func end(_ id: String) -> DLEnd? {
            if let i = leafIndex[id] { return .leaf(i) }
            if let c = clIndex[id] { return .cluster(c) }
            return nil
        }
        // First and last leaf inside a container, in model order.
        func proxy(_ c: Int, last: Bool) -> String? {
            let inside = leafIDs.indices.filter { leafAncestors[$0].contains(c) }
            guard let i = last ? inside.last : inside.first else { return nil }
            return leafIDs[i]
        }

        var labels: [(Int, DagreEdgeLabel)] = []
        for spec in p.edges {
            guard let s = end(spec.source), let t = end(spec.target) else { continue }
            var state = DLEdgeState(spec: spec, source: s, target: t)
            state.labelSize = (spec.labelW, spec.labelH)
            let sv: String?, tv: String?
            switch s { case .leaf(let i): sv = leafIDs[i]; case .cluster(let c): sv = proxy(c, last: true) }
            switch t { case .leaf(let i): tv = leafIDs[i]; case .cluster(let c): tv = proxy(c, last: false) }
            edges.append(state)
            guard let sv, let tv, leafSet.contains(sv), leafSet.contains(tv), !(sv == tv && s != t) else {
                edges[edges.count - 1].skipped = s != t
                continue
            }
            let label = DagreEdgeLabel(minlen: 1, weight: 1)
            if spec.mode != .none {
                label.width = spec.labelW
                label.height = spec.labelH
                label.labelpos = spec.mode == .beside ? .right : .center
            }
            try g.setEdge(sv, tv, label: label, name: spec.id)
            labels.append((edges.count - 1, label))
        }
        try SwiftDagreLayout.layout(g, options: options)

        for l in p.leaves {
            let n = g.node(l.id)
            let c = flow.toN(DLPoint(x: n?.x ?? 0, y: n?.y ?? 0))
            let size = flow.headerIsHorizontalInN ? (l.w, l.h) : (l.h, l.w)
            leafBox.append(DLRect(center: c, w: size.0, h: size.1))
        }
        for (e, label) in labels {
            let pts = label.points.map { flow.toN(DLPoint(x: $0.x, y: $0.y)) }
            if !edges[e].isSelf, pts.count > 2 { edges[e].dummies = Array(pts.dropFirst().dropLast()) }
            if edges[e].spec.mode != .none {
                let c = flow.toN(DLPoint(x: label.x, y: label.y))
                edges[e].label = c
                if edges[e].spec.mode == .onEdge {
                    edges[e].labelDummy = edges[e].dummies.firstIndex { abs($0.x - c.x) < 0.5 && abs($0.y - c.y) < 0.5 }
                }
            }
            if !flow.headerIsHorizontalInN { edges[e].labelSize = (edges[e].spec.labelH, edges[e].spec.labelW) }
        }
        clBox = [DLRect](repeating: DLRect(x: 0, y: 0, w: 0, h: 0), count: clIDs.count)
        recomputeClusters()
    }

    // MARK: Membership

    func ancestors(_ e: DLEnd) -> [Int] {
        switch e {
        case .leaf(let i): return leafAncestors[i]
        case .cluster(let c): return clAncestors[c]
        }
    }

    /// Strictly inside the container (an end that is the container itself is not).
    func endInside(_ e: DLEnd, _ c: Int) -> Bool { ancestors(e).contains(c) }

    func edgeEntersCluster(_ e: Int, _ c: Int) -> Bool {
        endInside(edges[e].source, c) || endInside(edges[e].target, c)
    }

    func edgeInternal(_ e: Int, _ c: Int) -> Bool {
        endInside(edges[e].source, c) && endInside(edges[e].target, c)
    }

    func edgeRelated(_ e: Int, _ c: Int) -> Bool {
        edgeEntersCluster(e, c) || edges[e].source == .cluster(c) || edges[e].target == .cluster(c)
    }

    func labelRect(_ e: Int) -> DLRect? {
        guard let c = edges[e].label, edges[e].spec.mode != .none else { return nil }
        return DLRect(center: c, w: edges[e].labelSize.w, h: edges[e].labelSize.h)
    }

    // MARK: Containers

    func recomputeClusters() {
        for c in clOrder {
            var box: DLRect?
            func add(_ r: DLRect) { box = box.map { $0.union(r) } ?? r }
            for (i, anc) in leafAncestors.enumerated() where anc.contains(c) { add(leafBox[i]) }
            for (k, anc) in clAncestors.enumerated() where anc.first == c && clBox[k].w > 0 { add(clBox[k]) }
            for e in edges.indices where edgeInternal(e, c) {
                if let r = labelRect(e) { add(r) }
                for d in edges[e].dummies { add(DLRect(x: d.x, y: d.y, w: 0, h: 0)) }
            }
            guard let b = box else { clBox[c] = DLRect(x: 0, y: 0, w: 0, h: 0); continue }
            let pad = clPad[c]
            clBox[c] = DLRect(x: b.x - pad.left, y: b.y - pad.top, w: b.w + pad.left + pad.right, h: b.h + pad.top + pad.bottom)
        }
    }

    func headerN(_ c: Int) -> DLRect {
        let real = flow.fromN(clBox[c])
        return flow.toN(DLRect(x: real.x, y: real.y, w: real.w, h: dlHeaderHeight))
    }

    func titleN(_ c: Int) -> DLRect {
        let real = flow.fromN(clBox[c])
        return flow.toN(DLRect(x: real.x + 12 - 3, y: real.y, w: clTitle[c] + 6, h: dlHeaderHeight))
    }

    /// Moves everything beyond `c` along one axis by `d` (cluster boxes follow).
    func shift(vertical: Bool, at c: Double, by d: Double) {
        func mv(_ v: inout Double) { if v > c { v += d } }
        for i in leafBox.indices {
            var m = vertical ? leafBox[i].midY : leafBox[i].midX
            let old = m
            mv(&m)
            if vertical { leafBox[i].y += m - old } else { leafBox[i].x += m - old }
        }
        for e in edges.indices {
            for k in edges[e].dummies.indices {
                if vertical { mv(&edges[e].dummies[k].y) } else { mv(&edges[e].dummies[k].x) }
            }
            if edges[e].label != nil {
                if vertical { mv(&edges[e].label!.y) } else { mv(&edges[e].label!.x) }
            }
        }
        if vertical {
            for i in ranks.indices { mv(&ranks[i].y) }
            for i in drafts.indices {
                for k in drafts[i].way.indices { mv(&drafts[i].way[k].y) }
                for k in drafts[i].jogs.indices { if var j = drafts[i].jogs[k] { mv(&j); drafts[i].jogs[k] = j } }
            }
            for i in drafts.indices {
                for k in drafts[i].route.indices { mv(&drafts[i].route[k].y) }
            }
            for i in placedH.indices { mv(&placedH[i].y) }
            for i in placedV.indices { mv(&placedV[i].y1); mv(&placedV[i].y2) }
            for key in selfRoutes.keys.sorted() {
                selfRoutes[key] = selfRoutes[key]!.map { q in var q = q; mv(&q.y); return q }
            }
            for i in extraObstacles.indices {
                var m = extraObstacles[i].rect.midY
                let old = m
                mv(&m)
                extraObstacles[i].rect.y += m - old
            }
        }
        recomputeClusters()
    }

    /// Inserts space until no container overlaps or crowds anything outside it.
    func separateContainers() {
        guard !clIDs.isEmpty else { return }
        let gap = 20.0, pointGap = 12.0
        var stuck: Set<String> = []
        enum Entity { case leaf(Int), cluster(Int), label(Int), point(Int, Int) }
        for _ in 0..<(60 + 8 * clIDs.count * clIDs.count) {
            var found: (Int, Entity, Double)?
            outer: for c in clOrder.reversed() where clBox[c].w > 0 {
                let box = clBox[c]
                for i in leafIDs.indices where !leafAncestors[i].contains(c) {
                    if box.inset(-gap).intersects(leafBox[i]), !stuck.contains("\(c)l\(i)") { found = (c, .leaf(i), gap); break outer }
                }
                for k in clIDs.indices where k != c && clBox[k].w > 0 && !clAncestors[k].contains(c) && !clAncestors[c].contains(k) {
                    if box.inset(-gap).intersects(clBox[k]), !stuck.contains("\(min(c, k))c\(max(c, k))") { found = (c, .cluster(k), gap); break outer }
                }
                for e in edges.indices where !edgeInternal(e, c) {
                    if let r = labelRect(e), box.inset(-gap / 2).intersects(r), !stuck.contains("\(c)t\(e)") { found = (c, .label(e), gap / 2); break outer }
                    if edgeRelated(e, c) { continue }
                    for (k, d) in edges[e].dummies.enumerated() where box.inset(-pointGap).contains(d) {
                        if !stuck.contains("\(c)p\(e).\(k)") { found = (c, .point(e, k), pointGap); break outer }
                    }
                }
            }
            guard let (c, entity, g) = found else { return }

            // Coordinates of what moves with each side.
            func atoms(_ cl: Int, vertical: Bool) -> [Double] {
                var out: [Double] = []
                for (i, anc) in leafAncestors.enumerated() where anc.contains(cl) { out.append(vertical ? leafBox[i].midY : leafBox[i].midX) }
                for e in edges.indices where edgeInternal(e, cl) {
                    if let l = edges[e].label { out.append(vertical ? l.y : l.x) }
                    for d in edges[e].dummies { out.append(vertical ? d.y : d.x) }
                }
                return out
            }
            let otherBox: DLRect
            var otherAtoms: (Bool) -> [Double]
            let key: String
            switch entity {
            case .leaf(let i):
                otherBox = leafBox[i]; otherAtoms = { [leafBox] v in [v ? leafBox[i].midY : leafBox[i].midX] }; key = "\(c)l\(i)"
            case .cluster(let k):
                otherBox = clBox[k]; otherAtoms = { v in atoms(k, vertical: v) }; key = "\(min(c, k))c\(max(c, k))"
            case .label(let e):
                otherBox = labelRect(e)!; let l = edges[e].label!; otherAtoms = { v in [v ? l.y : l.x] }; key = "\(c)t\(e)"
            case .point(let e, let k):
                let d = edges[e].dummies[k]; otherBox = DLRect(x: d.x, y: d.y, w: 0, h: 0); otherAtoms = { v in [v ? d.y : d.x] }; key = "\(c)p\(e).\(k)"
            }
            var best: (vertical: Bool, at: Double, by: Double)?
            for vertical in [true, false] {
                let a = atoms(c, vertical: vertical), b = otherAtoms(vertical)
                guard let aMin = a.min(), let aMax = a.max(), let bMin = b.min(), let bMax = b.max() else { continue }
                let aMid = vertical ? clBox[c].midY : clBox[c].midX
                let bMid = vertical ? otherBox.midY : otherBox.midX
                if aMid <= bMid {
                    guard aMax < bMin - 0.5 else { continue }
                    let need = (vertical ? clBox[c].maxY : clBox[c].maxX) + g - (vertical ? otherBox.minY : otherBox.minX)
                    if need > 0, best.map({ need < $0.by }) ?? true { best = (vertical, (aMax + bMin) / 2, need) }
                } else {
                    guard bMax < aMin - 0.5 else { continue }
                    let need = (vertical ? otherBox.maxY : otherBox.maxX) + g - (vertical ? clBox[c].minY : clBox[c].minX)
                    if need > 0, best.map({ need < $0.by }) ?? true { best = (vertical, (bMax + aMin) / 2, need) }
                }
            }
            if let best { shift(vertical: best.vertical, at: best.at, by: best.by + 0.5) } else { stuck.insert(key) }
        }
    }

    // MARK: Ranks

    func computeRanks() {
        var items: [(Double, Double)] = []
        for b in leafBox { items.append((b.midY, b.h / 2)) }
        for e in edges.indices {
            if let r = labelRect(e) { items.append((r.midY, r.h / 2)) }
            for d in edges[e].dummies { items.append((d.y, 0)) }
        }
        items.sort { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1 < $1.1) }
        ranks = []
        for (y, h) in items {
            if let last = ranks.last, abs(last.y - y) < 1 {
                ranks[ranks.count - 1].half = max(last.half, h)
            } else {
                ranks.append((y, h))
            }
        }
    }

    func rankOf(_ y: Double) -> (y: Double, half: Double)? {
        ranks.min { abs($0.y - y) < abs($1.y - y) }.flatMap { abs($0.y - y) < 1 ? $0 : nil }
    }

    func endBox(_ e: DLEnd) -> DLRect {
        switch e {
        case .leaf(let i): return leafBox[i]
        case .cluster(let c): return clBox[c]
        }
    }

    // MARK: Routing

    func route() {
        computeRanks()
        buildDrafts()
        assignPorts()
        avoidTitles()
        placeSelfLoops()
        placeStraightVerticals()
        placeJogs()
        finishRoutes()
        placeLabels()
    }

    func buildDrafts() {
        for (e, state) in edges.enumerated() where !state.isSelf {
            let sBox = endBox(state.source), tBox = endBox(state.target)
            var dummies = state.dummies
            // Which way does the dagre chain run? Compare the ranks of the leaves it was laid out between.
            let sy = dummies.first?.y ?? sBox.midY, ty = dummies.last?.y ?? tBox.midY
            var forward: Bool
            if dummies.isEmpty {
                forward = proxyY(state.source, last: true) <= proxyY(state.target, last: false)
            } else {
                forward = dummies.count == 1 ? proxyY(state.source, last: true) <= dummies[0].y : sy <= ty
            }
            var upper = state.source, lower = state.target
            var labelIdx = state.labelDummy
            if !forward {
                swap(&upper, &lower)
                dummies.reverse()
                labelIdx = labelIdx.map { dummies.count - 1 - $0 }
            }
            // Drop the dummies inside a container end: the edge stops at its border.
            if case .cluster(let c) = lower {
                let box = clBox[c].inset(-1)
                while let last = dummies.last, box.contains(last) { dummies.removeLast() }
            }
            if case .cluster(let c) = upper {
                let box = clBox[c].inset(-1)
                var drop = 0
                while drop < dummies.count, box.contains(dummies[drop]) { drop += 1 }
                dummies.removeFirst(drop)
                labelIdx = labelIdx.map { $0 - drop }
            }
            if let l = labelIdx, l < 0 || l >= dummies.count { labelIdx = nil }
            let ub = endBox(upper), lb = endBox(lower)
            var way = [DLPoint(x: ub.midX, y: ub.maxY)] + dummies + [DLPoint(x: lb.midX, y: lb.minY)]
            var ok = true
            for k in 1..<way.count where way[k].y <= way[k - 1].y + 0.5 { ok = false }
            if !ok { way = [] }
            let anchorS = state.spec.sourceAnchor.map { anchorN(state.source, $0) }
            let anchorT = state.spec.targetAnchor.map { anchorN(state.target, $0) }
            drafts.append(DLDraft(edge: e, reversed: !forward, upper: upper, lower: lower, way: way,
                                  labelWay: labelIdx.map { $0 + 1 }, jogs: Array(repeating: nil, count: max(way.count - 1, 0)),
                                  anchorUpper: forward ? anchorS : anchorT, anchorLower: forward ? anchorT : anchorS))
        }
    }

    func proxyY(_ e: DLEnd, last: Bool) -> Double {
        switch e {
        case .leaf(let i): return leafBox[i].midY
        case .cluster(let c):
            let inside = leafIDs.indices.filter { leafAncestors[$0].contains(c) }
            guard let i = last ? inside.last : inside.first else { return clBox[c].midY }
            return leafBox[i].midY
        }
    }

    /// A box-relative real-frame point inside a leaf (a direction-override box), in the routing frame.
    func anchorN(_ e: DLEnd, _ a: DLPoint) -> DLPoint {
        let real = flow.fromN(endBox(e))
        return flow.toN(DLPoint(x: real.x + a.x, y: real.y + a.y))
    }

    /// Spreads the edges that share a side of a node along it.
    func assignPorts() {
        struct Attach { var draft: Int; var top: Bool; var neighbor: Double; var preferred: Double?; var order: Int }
        var sides: [(key: String, box: DLRect, isLeaf: Bool, items: [Attach])] = []
        var sideIndex: [String: Int] = [:]
        func add(_ e: DLEnd, top: Bool, _ a: Attach) {
            let key: String
            let isLeaf: Bool
            switch e {
            case .leaf(let i): key = "l\(i)\(top ? "t" : "b")"; isLeaf = !isBlock(i)
            case .cluster(let c): key = "c\(c)\(top ? "t" : "b")"; isLeaf = false
            }
            if let k = sideIndex[key] { sides[k].items.append(a) } else {
                sideIndex[key] = sides.count
                sides.append((key, endBox(e), isLeaf, [a]))
            }
        }
        for (d, draft) in drafts.enumerated() where draft.way.count >= 2 {
            let n = draft.way.count
            add(draft.upper, top: false, Attach(draft: d, top: false, neighbor: draft.way.count > 2 ? draft.way[1].x : endBox(draft.lower).midX,
                                                preferred: draft.anchorUpper?.x, order: d))
            add(draft.lower, top: true, Attach(draft: d, top: true, neighbor: n > 2 ? draft.way[n - 2].x : endBox(draft.upper).midX,
                                               preferred: draft.anchorLower?.x, order: d))
        }
        // Self-loops leave from the bottom, rightmost.
        for (e, state) in edges.enumerated() where state.isSelf {
            if case .leaf = state.source { add(state.source, top: false, Attach(draft: -1 - e, top: false, neighbor: .infinity, preferred: nil, order: e)) }
        }
        for side in sides {
            let items = side.items.sorted { $0.neighbor < $1.neighbor || ($0.neighbor == $1.neighbor && $0.order < $1.order) }
            let box = side.box
            var xs: [Double]
            if side.isLeaf {
                let n = Double(items.count)
                xs = items.indices.map { box.minX + box.w * Double($0 + 1) / (n + 1) }
                // Where the next point is straight above or below, go straight.
                // Others keep their order around it, at least 12 pt apart, inside the side.
                if items.count > 1 {
                    let even = xs
                    var fixed = [Bool](repeating: false, count: xs.count)
                    for (k, a) in items.enumerated() where a.neighbor.isFinite && a.neighbor > box.minX + 8 && a.neighbor < box.maxX - 8 {
                        if k > 0, fixed[k - 1], a.neighbor < xs[k - 1] + 12 { continue }
                        xs[k] = a.neighbor; fixed[k] = true
                    }
                    for k in 1..<xs.count where xs[k] < xs[k - 1] + 12 {
                        if !fixed[k] { xs[k] = xs[k - 1] + 12 } else {
                            var j = k - 1
                            while j >= 0, !fixed[j], xs[j] > xs[j + 1] - 12 { xs[j] = xs[j + 1] - 12; j -= 1 }
                        }
                    }
                    let ordered = (1..<xs.count).allSatisfy { xs[$0] >= xs[$0 - 1] + 11.9 }
                    if !ordered || (xs.first ?? 0) < box.minX + 4 || (xs.last ?? 0) > box.maxX - 4 { xs = even }
                }
            } else {
                // Containers and boxes: as straight as possible, then at least 12 pt apart.
                let lo = box.minX + min(16, box.w / 4), hi = box.maxX - min(16, box.w / 4)
                xs = items.map { a in
                    var want = a.preferred ?? a.neighbor
                    if !want.isFinite { want = box.midX }
                    return min(max(want, lo), hi)
                }
                // Not through the title of a box's header band.
                if let title = blockTitleN(side.key, box: box) {
                    xs = xs.map { x in x > title.minX - 4 && x < title.maxX + 4 ? min(title.maxX + 6, hi) : x }
                }
                for k in 1..<max(xs.count, 1) where xs[k] < xs[k - 1] + 12 { xs[k] = xs[k - 1] + 12 }
                if let last = xs.last, last > hi {
                    let over = last - hi
                    xs = xs.map { $0 - over }
                }
            }
            for (a, x) in zip(items, xs) {
                if a.draft < 0 {
                    selfPort[-1 - a.draft] = x
                } else if a.top {
                    drafts[a.draft].way[drafts[a.draft].way.count - 1].x = x
                } else {
                    drafts[a.draft].way[0].x = x
                }
            }
        }
    }

    var selfPort: [Int: Double] = [:]

    /// The title of a direction-override box when the side is the one its header band lies on.
    func blockTitleN(_ key: String, box: DLRect) -> DLRect? {
        guard key.hasPrefix("l"), let i = Int(key.dropFirst().dropLast()), let title = p.leaves[i].title, title > 0 else { return nil }
        let top = key.hasSuffix("t")
        guard (flow == .down && top) || (flow == .up && !top) else { return nil }
        let real = flow.fromN(box)
        return flow.toN(DLRect(x: real.x + 12 - 3, y: real.y, w: title + 6, h: dlHeaderHeight))
    }

    /// A port whose vertical crosses a container's header band through its title
    /// moves sideways along its node, where there is room.
    func avoidTitles() {
        guard flow.headerIsHorizontalInN, !clIDs.isEmpty else { return }
        for d in drafts.indices where drafts[d].way.count >= 2 {
            for lowerEnd in [true, false] {
                let end = lowerEnd ? drafts[d].lower : drafts[d].upper
                guard case .leaf(let i) = end else { continue }
                let n = drafts[d].way.count
                let k = lowerEnd ? n - 1 : 0
                let port = drafts[d].way[k], next = drafts[d].way[lowerEnd ? n - 2 : 1]
                for c in leafAncestors[i] {
                    let title = titleN(c)
                    let reach = DLPoint(x: port.x, y: next.y)
                    guard title.crossedBy(port, reach) || title.inset(-0.5).crossedBy(port, reach) else { continue }
                    let box = leafBox[i]
                    let others = drafts.indices.filter { $0 != d }.flatMap { o -> [Double] in
                        var xs: [Double] = []
                        if drafts[o].way.count >= 2 {
                            if drafts[o].lower == end { xs.append(drafts[o].way[drafts[o].way.count - 1].x) }
                            if drafts[o].upper == end { xs.append(drafts[o].way[0].x) }
                        }
                        return xs
                    }
                    for x in [title.maxX + 6, title.minX - 6] where x > box.minX + 6 && x < box.maxX - 6 && others.allSatisfy({ abs($0 - x) >= 10 }) {
                        drafts[d].way[k].x = x
                        break
                    }
                }
            }
        }
    }

    func isBlock(_ leaf: Int) -> Bool { blockLeafIDs.contains(leafIDs[leaf]) }

    /// The leaves an edge is anchored to (sequence-style blocks). Computed once: a scan of every edge per leaf made
    /// `assignPorts` quadratic in the size of the graph (step 6's chain scaling).
    lazy var blockLeafIDs: Set<String> = {
        var ids = Set<String>()
        for e in p.edges {
            if e.sourceAnchor != nil { ids.insert(e.source) }
            if e.targetAnchor != nil { ids.insert(e.target) }
        }
        return ids
    }()

    func placeSelfLoops() {
        var count: [Int: Int] = [:]
        for (e, state) in edges.enumerated() where state.isSelf {
            guard case .leaf(let i) = state.source else { continue }
            let k = count[i, default: 0]
            count[i] = k + 1
            let b = leafBox[i]
            let xp = selfPort[e] ?? (b.maxX - b.w / 4)
            let lw = state.spec.mode == .none ? 0 : state.labelSize.w
            let d = max(20, lw / 2 + 10) + Double(k) * 18
            let ee = 14 + Double(k) * 8
            let pts = [DLPoint(x: xp, y: b.maxY), DLPoint(x: xp, y: b.maxY + ee), DLPoint(x: b.maxX + d, y: b.maxY + ee),
                       DLPoint(x: b.maxX + d, y: b.midY), DLPoint(x: b.maxX, y: b.midY)]
            selfRoutes[e] = pts
            placedH.append(DLHSeg(y: b.maxY + ee, x1: xp, x2: b.maxX + d, owner: -1 - e))
            placedV.append(DLVSeg(x: xp, y1: b.maxY, y2: b.maxY + ee, owner: -1 - e))
            placedV.append(DLVSeg(x: b.maxX + d, y1: b.midY, y2: b.maxY + ee, owner: -1 - e))
            if state.spec.mode != .none {
                edges[e].label = DLPoint(x: b.maxX + d, y: (b.midY + b.maxY + ee) / 2)
            }
        }
    }

    func placeStraightVerticals() {
        for (d, draft) in drafts.enumerated() where draft.way.count >= 2 {
            for k in 1..<draft.way.count where abs(draft.way[k].x - draft.way[k - 1].x) < 0.5 {
                drafts[d].way[k].x = draft.way[k - 1].x
                placedV.append(DLVSeg(x: draft.way[k].x, y1: draft.way[k - 1].y, y2: draft.way[k].y, owner: d))
            }
        }
    }

    // MARK: Rules shared by the jog search and the final check

    /// Cost of a segment of draft `d`: ≥ 10_000 when it breaks a rule.
    /// The leaves, labels, extra obstacles and containers that can touch any segment inside `region` (step 5): a
    /// segment's cost only counts things whose box meets the segment's own box, which lies inside the region, so
    /// leaving out the rest gives the same cost, in the same order of additions.
    struct CostScope { var leaves: [Int]; var labels: [Int]; var obstacles: [Int]; var clusters: [Int] }

    func costScope(_ region: DLRect) -> CostScope {
        CostScope(
            leaves: leafBox.indices.filter { leafBox[$0].intersects(region) },
            labels: edges.indices.filter { labelRect($0)?.intersects(region) ?? false },
            obstacles: extraObstacles.indices.filter { extraObstacles[$0].0.intersects(region) },
            clusters: clIDs.indices.filter { clBox[$0].w > 0 && clBox[$0].inset(-4).intersects(region) })
    }

    func segmentCost(_ a: DLPoint, _ b: DLPoint, draft d: Int, isFirst: Bool, isLast: Bool, scope: CostScope? = nil) -> Double {
        let draft = drafts[d]
        let e = draft.edge
        var cost = 0.0
        let lo = DLRect(x: min(a.x, b.x) - 4, y: min(a.y, b.y) - 4, w: abs(a.x - b.x) + 8, h: abs(a.y - b.y) + 8)
        for i in scope?.leaves ?? Array(leafBox.indices) where leafBox[i].intersects(lo) {
            let box = leafBox[i]
            if isFirst, draft.upper == .leaf(i) { continue }
            if isLast, draft.lower == .leaf(i) { continue }
            if box.inset(-3).crossedBy(a, b) { cost += 10_000 }
        }
        for o in scope?.labels ?? Array(edges.indices) where o != e {
            if let r = labelRect(o), r.intersects(lo), r.inset(-3).crossedBy(a, b) { cost += 10_000 }
        }
        for k in scope?.obstacles ?? Array(extraObstacles.indices) {
            let (rect, owner) = extraObstacles[k]
            if owner != e && rect.intersects(lo) && rect.crossedBy(a, b) { cost += 10_000 }
        }
        let horizontal = abs(a.y - b.y) < 0.01
        for c in scope?.clusters ?? Array(clIDs.indices) where clBox[c].w > 0 && clBox[c].inset(-4).intersects(lo) {
            let related = edgeRelated(e, c)
            let enters = edgeEntersCluster(e, c)
            if !related {
                if clBox[c].inset(-2).crossedBy(a, b) { cost += 10_000 }
                continue
            }
            if !enters {
                // The edge ends at this container: it stops at the border.
                if clBox[c].inset(1).crossedBy(a, b) { cost += 10_000 }
                continue
            }
            let header = headerN(c)
            if header.inset(0.5).crossedBy(a, b) {
                let parallel = horizontal == flow.headerIsHorizontalInN
                if parallel { cost += 10_000 } else if titleN(c).crossedBy(a, b) { cost += 300 }
            }
            // Entering through a side that is not the header's: allowed, a little dearer.
            if horizontal == flow.headerIsHorizontalInN, crossesBorder(clBox[c], a, b) { cost += 40 }
        }
        return cost
    }

    func crossesBorder(_ r: DLRect, _ a: DLPoint, _ b: DLPoint) -> Bool {
        r.contains(a) != r.contains(b)
    }

    // MARK: Jogs

    func placeJogs() {
        struct Request { var draft: Int; var pair: Int }
        var requests: [Request] = []
        for (d, draft) in drafts.enumerated() where draft.way.count >= 2 {
            for k in 0..<(draft.way.count - 1) where abs(draft.way[k].x - draft.way[k + 1].x) >= 0.5 {
                requests.append(Request(draft: d, pair: k))
            }
        }
        requests.sort { a, b in
            let ya = drafts[a.draft].way[a.pair].y, yb = drafts[b.draft].way[b.pair].y
            if abs(ya - yb) > 0.5 { return ya < yb }
            let sa = abs(drafts[a.draft].way[a.pair].x - drafts[a.draft].way[a.pair + 1].x)
            let sb = abs(drafts[b.draft].way[b.pair].x - drafts[b.draft].way[b.pair + 1].x)
            if abs(sa - sb) > 0.5 { return sa > sb }
            return (a.draft, a.pair) < (b.draft, b.pair)
        }
        for r in requests {
            guard abs(drafts[r.draft].way[r.pair].x - drafts[r.draft].way[r.pair + 1].x) >= 0.5 else { continue }
            var tries = 0
            while true {
                let best = bestJog(r.draft, r.pair)
                if best.cost < 10_000 || tries >= 4 {
                    commitJog(r.draft, r.pair, best)
                    break
                }
                tries += 1
                insertRoom(r.draft, r.pair, lo: best.lo, hi: best.hi)
            }
        }
    }

    /// The vertical room a jog in gap `k` (between waypoints k and k+1) has: below the
    /// upper rank's band (or container border), above the lower one's.
    func jogRange(_ d: Int, _ k: Int) -> (Double, Double) {
        let draft = drafts[d]
        let a = draft.way[k], b = draft.way[k + 1]
        var lo = a.y, hi = b.y
        if k == 0 {
            if case .leaf = draft.upper, let r = rankOf(endBox(draft.upper).midY) { lo = max(lo, r.y + r.half) }
        } else if let r = rankOf(a.y) { lo = r.y + r.half }
        if k + 1 == draft.way.count - 1 {
            if case .leaf = draft.lower, let r = rankOf(endBox(draft.lower).midY) { hi = min(hi, r.y - r.half) }
        } else if let r = rankOf(b.y) { hi = r.y - r.half }
        return (lo, hi)
    }

    struct JogChoice { var gap: Int; var y: Double; var cost: Double; var lo: Double; var hi: Double; var first: Int; var last: Int }

    /// The change of column between waypoints k and k+1 may happen in any gap of the
    /// straight run around it (dummies that line up above k or below k+1), not only in
    /// gap k: the cheapest height in all of them wins.
    func bestJog(_ d: Int, _ k: Int) -> JogChoice {
        let draft = drafts[d]
        let n = draft.way.count
        let xa = draft.way[k].x, xb = draft.way[k + 1].x
        func movable(_ j: Int) -> Bool { j > 0 && j < n - 1 && j != draft.labelWay }
        var first = k
        while first > 0, movable(first), abs(draft.way[first - 1].x - xa) < 0.5 { first -= 1 }
        var last = k + 1
        while last < n - 1, movable(last), abs(draft.way[last + 1].x - xb) < 0.5 { last += 1 }
        let a = draft.way[first], b = draft.way[last]
        let x1 = min(xa, xb), x2 = max(xa, xb)
        let nearH = placedH.filter { $0.owner != d && min(max($0.x1, $0.x2), x2) - max(min($0.x1, $0.x2), x1) > -6 }
        let nearV = placedV.filter { $0.owner != d }
        // Only the verticals the two tests below can count (step 5: filtering per height made a graph at R8's bound
        // spend most of its time here); the tests themselves are unchanged.
        let crossingV = nearV.filter { $0.x > x1 + 0.5 && $0.x < x2 - 0.5 }
        let besideV = nearV.filter { abs($0.x - xa) < 3 || abs($0.x - xb) < 3 }
        let isFirst = first == 0, isLast = last == n - 1
        var best = JogChoice(gap: k, y: 0, cost: .infinity, lo: 0, hi: 0, first: first, last: last)
        let m = 6.0
        // Every segment tried below lies between the two columns and between the run's ends and the gaps' heights.
        var yLo = min(a.y, b.y), yHi = max(a.y, b.y)
        for g in first..<last { let (l, h) = jogRange(d, g); yLo = min(yLo, l, h); yHi = max(yHi, l, h) }
        let scope = costScope(DLRect(x: x1 - 4, y: yLo - 4, w: x2 - x1 + 8, h: yHi - yLo + 8))
        for g in first..<last {
            let (lo, hi) = jogRange(d, g)
            var candidates: [Double] = []
            if hi - lo >= 2 * m {
                // Every point of the gap, or 160 evenly spaced heights in a tall one (step 5: inserted room made gaps
                // grow with the number of edges through them, and each height costs a scan of every placed segment,
                // so 40 parallel edges took 10 s).
                let step = max(1, (hi - lo - 2 * m) / 160)
                var y = lo + m
                while y <= hi - m + 0.001 { candidates.append(y); y += step }
            }
            candidates.append((lo + hi) / 2)
            let pref = (lo + hi) / 2
            for y in candidates {
                let p1 = DLPoint(x: xa, y: y), p2 = DLPoint(x: xb, y: y)
                var cost = abs(y - pref) * 0.2 + (g == k ? 0 : 6)
                cost += segmentCost(DLPoint(x: xa, y: a.y), p1, draft: d, isFirst: isFirst, isLast: false, scope: scope)
                cost += segmentCost(p1, p2, draft: d, isFirst: false, isLast: false, scope: scope)
                cost += segmentCost(p2, DLPoint(x: xb, y: b.y), draft: d, isFirst: false, isLast: isLast, scope: scope)
                for h in nearH {
                    if abs(h.y - y) < 8 { cost += 10_000 }
                    let hx1 = min(h.x1, h.x2), hx2 = max(h.x1, h.x2)
                    if xa > hx1 + 0.5, xa < hx2 - 0.5, h.y > min(a.y, y), h.y < max(a.y, y) { cost += 30 }
                    if xb > hx1 + 0.5, xb < hx2 - 0.5, h.y > min(b.y, y), h.y < max(b.y, y) { cost += 30 }
                }
                for v in crossingV where v.x > x1 + 0.5 && v.x < x2 - 0.5 && y > min(v.y1, v.y2) && y < max(v.y1, v.y2) { cost += 30 }
                for v in besideV {
                    if abs(v.x - xa) < 3, min(max(v.y1, v.y2), max(a.y, y)) - max(min(v.y1, v.y2), min(a.y, y)) > 1 { cost += 10_000 }
                    if abs(v.x - xb) < 3, min(max(v.y1, v.y2), max(b.y, y)) - max(min(v.y1, v.y2), min(b.y, y)) > 1 { cost += 10_000 }
                }
                if cost < best.cost - 1e-9 { best = JogChoice(gap: g, y: y, cost: cost, lo: lo, hi: hi, first: first, last: last) }
            }
        }
        if best.cost == .infinity { best.lo = draft.way[k].y; best.hi = draft.way[k + 1].y; best.y = (best.lo + best.hi) / 2 }
        return best
    }

    func commitJog(_ d: Int, _ k: Int, _ choice: JogChoice) {
        let xa = drafts[d].way[k].x, xb = drafts[d].way[k + 1].x
        for j in choice.first...choice.last { drafts[d].way[j].x = j <= choice.gap ? xa : xb }
        drafts[d].jogs[choice.gap] = choice.y
        rebuildPlaced(d)
    }

    /// The segments of draft `d` as far as they are decided, for the other drafts' searches.
    func rebuildPlaced(_ d: Int) {
        placedH.removeAll { $0.owner == d }
        placedV.removeAll { $0.owner == d }
        let way = drafts[d].way
        for k in 0..<(way.count - 1) {
            if let y = drafts[d].jogs[k] {
                placedH.append(DLHSeg(y: y, x1: way[k].x, x2: way[k + 1].x, owner: d))
                placedV.append(DLVSeg(x: way[k].x, y1: way[k].y, y2: y, owner: d))
                placedV.append(DLVSeg(x: way[k + 1].x, y1: y, y2: way[k + 1].y, owner: d))
            } else if abs(way[k].x - way[k + 1].x) < 0.5 {
                placedV.append(DLVSeg(x: way[k].x, y1: way[k].y, y2: way[k + 1].y, owner: d))
            }
        }
    }

    /// Makes room in a gap: splits it at the container borders that cross the jog's
    /// span and inserts space in the middle of the largest piece.
    func insertRoom(_ d: Int, _ k: Int, lo: Double, hi: Double) {
        let a = drafts[d].way[k], b = drafts[d].way[k + 1]
        let x1 = min(a.x, b.x) - 4, x2 = max(a.x, b.x) + 4
        var cuts = [lo, hi]
        for c in clIDs.indices where clBox[c].w > 0 && clBox[c].maxX > x1 && clBox[c].minX < x2 {
            for y in [clBox[c].minY, headerN(c).maxY, clBox[c].maxY] where y > lo && y < hi { cuts.append(y) }
        }
        cuts.sort()
        var at = (lo + hi) / 2, size = -1.0
        for i in 1..<cuts.count where cuts[i] - cuts[i - 1] > size {
            size = cuts[i] - cuts[i - 1]
            at = (cuts[i] + cuts[i - 1]) / 2
        }
        if hi <= lo { at = lo - 0.01 }
        shift(vertical: true, at: at, by: 14)
    }

    // MARK: Finishing

    func finishRoutes() {
        finishedRouteBounds = []
        for d in drafts.indices {
            let draft = drafts[d]
            var pts: [DLPoint] = []
            if draft.way.count >= 2 {
                pts.append(draft.way[0])
                for k in 0..<(draft.way.count - 1) {
                    if let y = draft.jogs[k] {
                        pts.append(DLPoint(x: draft.way[k].x, y: y))
                        pts.append(DLPoint(x: draft.way[k + 1].x, y: y))
                    }
                    pts.append(draft.way[k + 1])
                }
            }
            pts = dlSimplify(pts)
            if pts.count >= 2 { pts = detourTitles(pts, d) }
            if pts.count < 2 || !routeIsClean(pts, d) || sharesTrack(pts, d) {
                if let maze = mazeRoute(d) { pts = maze } else if pts.count < 2 { pts = fallbackRoute(d) }
            }
            drafts[d].route = pts
            finishedRouteBounds.append(Self.bounds(of: pts))
            // Labels whose dummy was dropped (or rerouted) go on the longest rank-axis segment.
            let e = draft.edge
            if edges[e].spec.mode == .onEdge {
                let onWay = draft.labelWay.map { draft.way.indices.contains($0) ? draft.way[$0] : nil } ?? nil
                if let q = onWay, pointOnRoute(q, pts) {
                    edges[e].label = q
                } else {
                    edges[e].label = labelSpot(pts, e)
                }
            }
        }
    }

    /// Every route, the self-loops included, in the routing frame.
    func allRoutes() -> [(edge: Int, points: [DLPoint])] {
        var out = drafts.map { ($0.edge, $0.route) }
        for e in selfRoutes.keys.sorted() { out.append((e, selfRoutes[e]!)) }
        return out
    }

    /// How badly a label at `r` collides (≥ 10_000 when it may not go there).
    func labelCost(_ r: DLRect, edge e: Int, placed: [DLRect], routes: [(edge: Int, points: [DLPoint])]) -> Double {
        var cost = 0.0
        for b in leafBox where b.inset(-2).intersects(r) { cost += 10_000 }
        for q in placed where q.inset(-2).intersects(r) { cost += 10_000 }
        for c in clIDs.indices where clBox[c].w > 0 {
            if headerN(c).inset(-1).intersects(r) { cost += 10_000 }
            let inside = clBox[c].contains(DLPoint(x: r.minX, y: r.minY)) && clBox[c].contains(DLPoint(x: r.maxX, y: r.maxY))
            if !inside && clBox[c].intersects(r) { cost += 10_000 }
        }
        for (o, pts) in routes where o != e && pts.count >= 2 {
            for k in 1..<pts.count where r.inset(-1).crossedBy(pts[k - 1], pts[k]) { cost += 10_000 }
        }
        return cost
    }

    /// Labels whose place dagre reserved stay there when it is still clear; the others
    /// are moved along their own route to the first clear spot nearest a segment's middle.
    func placeLabels() {
        let routes = allRoutes()
        var placed: [DLRect] = []
        var pending: [Int] = []
        for e in edges.indices where edges[e].spec.mode != .none {
            guard let r = labelRect(e) else { continue }
            if labelCost(r, edge: e, placed: placed, routes: routes) < 10_000 { placed.append(r) } else { pending.append(e) }
        }
        for e in pending {
          for attempt in 0..<3 {
            let routes = allRoutes()
            placed = edges.indices.filter { $0 != e && edges[$0].spec.mode != .none && (!pending.contains($0) || pending.firstIndex(of: $0)! < pending.firstIndex(of: e)!) }.compactMap { labelRect($0) }
            guard let route = routes.first(where: { $0.edge == e })?.points, route.count >= 2 else { break }
            let w = edges[e].labelSize.w, h = edges[e].labelSize.h
            var best: (DLPoint, Double)?
            var order = Array(1..<route.count)
            order.sort { a, b in
                let va = abs(route[a].x - route[a - 1].x) < 0.5, vb = abs(route[b].x - route[b - 1].x) < 0.5
                let flowAligned = { (v: Bool) in v }
                if flowAligned(va) != flowAligned(vb) { return va }
                let la = abs(route[a].x - route[a - 1].x) + abs(route[a].y - route[a - 1].y)
                let lb = abs(route[b].x - route[b - 1].x) + abs(route[b].y - route[b - 1].y)
                return la > lb || (la == lb && a < b)
            }
            for (rankK, k) in order.enumerated() {
                let a = route[k - 1], b = route[k]
                let len = abs(a.x - b.x) + abs(a.y - b.y)
                var t = 0.0
                while t <= len / 2 {
                    for sign in [1.0, -1.0] {
                        let f = len > 0 ? 0.5 + sign * t / len : 0.5
                        let c = DLPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
                        let rect = DLRect(center: c, w: w, h: h)
                        let cost = labelCost(rect, edge: e, placed: placed, routes: routes) + t * 0.5 + Double(rankK) * 20
                        if best.map({ cost < $0.1 }) ?? true { best = (c, cost) }
                    }
                    t += 4
                }
            }
            guard let best else { break }
            edges[e].label = best.0
            if best.1 < 10_000 || attempt == 2 { break }
            // No clear spot: make room on the rank axis where the label wants to be, and try again.
            shift(vertical: true, at: best.0.y - 0.01, by: h + 8)
          }
        }
    }

    func pointOnRoute(_ q: DLPoint, _ pts: [DLPoint]) -> Bool {
        guard pts.count >= 2 else { return false }
        for k in 1..<pts.count {
            let a = pts[k - 1], b = pts[k]
            if abs(a.x - b.x) < 0.5, abs(q.x - a.x) < 0.5, q.y >= min(a.y, b.y) - 0.5, q.y <= max(a.y, b.y) + 0.5 { return true }
            if abs(a.y - b.y) < 0.5, abs(q.y - a.y) < 0.5, q.x >= min(a.x, b.x) - 0.5, q.x <= max(a.x, b.x) + 0.5 { return true }
        }
        return false
    }

    func labelSpot(_ pts: [DLPoint], _ e: Int) -> DLPoint {
        guard pts.count >= 2 else { return pts.first ?? DLPoint(x: 0, y: 0) }
        var bestK = 1, bestLen = -1.0
        for k in 1..<pts.count {
            let vertical = abs(pts[k].x - pts[k - 1].x) < 0.5
            let len = abs(pts[k].x - pts[k - 1].x) + abs(pts[k].y - pts[k - 1].y) + (vertical ? 1000 : 0)
            if len > bestLen { bestLen = len; bestK = k }
        }
        return DLPoint(x: (pts[bestK].x + pts[bestK - 1].x) / 2, y: (pts[bestK].y + pts[bestK - 1].y) / 2)
    }

    /// Runs along a route already finished (or a self-loop).
    /// The bounding box of each route `finishRoutes` has set so far, by draft (`sharesTrack` reads the earlier ones).
    var finishedRouteBounds: [DLRect?] = []

    static func bounds(of pts: [DLPoint]) -> DLRect? {
        guard let first = pts.first else { return nil }
        var r = DLRect(x: first.x, y: first.y, w: 0, h: 0)
        for q in pts.dropFirst() { r = r.union(DLRect(x: q.x, y: q.y, w: 0, h: 0)) }
        return r
    }

    func sharesTrack(_ pts: [DLPoint], _ d: Int) -> Bool {
        // Only a route whose box comes within 2 pt of this one's can share a track with it (both tests below need
        // the segments within 2 pt across and overlapping by more than 2 pt along), so the others are filtered by
        // box first: the same answer, without walking every earlier route's segments for every edge.
        guard let mine = Self.bounds(of: pts)?.inset(-2) else { return false }
        var others: [[DLPoint]] = drafts.indices.filter { o in
            o < d && (o >= finishedRouteBounds.count || finishedRouteBounds[o].map { $0.intersects(mine) } ?? true)
        }.map { drafts[$0].route }
        for e in selfRoutes.keys.sorted() { others.append(selfRoutes[e]!) }
        for k in 1..<pts.count {
            let a = pts[k - 1], b = pts[k]
            for o in others where o.count >= 2 {
                for j in 1..<o.count {
                    let c = o[j - 1], e = o[j]
                    if abs(a.y - b.y) < 0.5, abs(c.y - e.y) < 0.5, abs(a.y - c.y) < 2,
                       min(max(a.x, b.x), max(c.x, e.x)) - max(min(a.x, b.x), min(c.x, e.x)) > 2 { return true }
                    if abs(a.x - b.x) < 0.5, abs(c.x - e.x) < 0.5, abs(a.x - c.x) < 2,
                       min(max(a.y, b.y), max(c.y, e.y)) - max(min(a.y, b.y), min(c.y, e.y)) > 2 { return true }
                }
            }
        }
        return false
    }

    func routeIsClean(_ pts: [DLPoint], _ d: Int) -> Bool {
        for k in 1..<pts.count where segmentCost(pts[k - 1], pts[k], draft: d, isFirst: k == 1, isLast: k == pts.count - 1) >= 10_000 {
            return false
        }
        return true
    }

    func obstaclesFor(_ d: Int) -> [DLRect] {
        let draft = drafts[d]
        let e = draft.edge
        var out: [DLRect] = []
        for (i, b) in leafBox.enumerated() {
            if draft.upper == .leaf(i) || draft.lower == .leaf(i) { out.append(b) } else { out.append(b.inset(-6)) }
        }
        for o in edges.indices where o != e { if let r = labelRect(o) { out.append(r.inset(-3)) } }
        for c in clIDs.indices where clBox[c].w > 0 {
            if !edgeRelated(e, c) { out.append(clBox[c].inset(-4)) }
            else if !edgeEntersCluster(e, c) { out.append(clBox[c]) }
            else { out.append(headerN(c).inset(-1)) }
        }
        return out
    }

    func mazeRoute(_ d: Int) -> [DLPoint]? {
        let draft = drafts[d]
        let ub = endBox(draft.upper), lb = endBox(draft.lower)
        var bounds = ub.union(lb)
        for b in leafBox { bounds = bounds.union(b) }
        for c in clIDs.indices where clBox[c].w > 0 { bounds = bounds.union(clBox[c]) }
        bounds = bounds.inset(-40)
        // Routes already made are obstacles too, so two rerouted edges do not share a track.
        var obstacles = obstaclesFor(d)
        for o in drafts.indices where o != d && drafts[o].route.count >= 2 {
            let r = drafts[o].route
            for k in 1..<r.count {
                let a = r[k - 1], b = r[k]
                obstacles.append(DLRect(x: min(a.x, b.x) - 4, y: min(a.y, b.y) - 4, w: abs(a.x - b.x) + 8, h: abs(a.y - b.y) + 8))
            }
        }
        guard let path = DLMaze.route(starts: sidePoints(ub), goals: sidePoints(lb), obstacles: obstacles, bounds: bounds) else { return nil }
        return path
    }

    /// The middle and the quarter points of each side.
    func sidePoints(_ r: DLRect) -> [DLPoint] {
        var out: [DLPoint] = []
        for f in [0.5, 0.25, 0.75] {
            out += [DLPoint(x: r.minX + r.w * f, y: r.minY), DLPoint(x: r.minX + r.w * f, y: r.maxY),
                    DLPoint(x: r.minX, y: r.minY + r.h * f), DLPoint(x: r.maxX, y: r.minY + r.h * f)]
        }
        return out
    }

    /// Where a vertical crosses a container's header band through its title, it steps
    /// sideways past the title above the container and back in the free band below the header.
    func detourTitles(_ input: [DLPoint], _ d: Int) -> [DLPoint] {
        guard flow.headerIsHorizontalInN, !clIDs.isEmpty else { return input }
        var pts = input
        var changed = true
        var guardCount = 0
        while changed && guardCount < 8 {
            changed = false
            guardCount += 1
            for k in 1..<pts.count {
                let a = pts[k - 1], b = pts[k]
                guard abs(a.x - b.x) < 0.01 else { continue }
                for c in clIDs.indices where clBox[c].w > 0 && edgeEntersCluster(drafts[d].edge, c) {
                    let title = titleN(c), header = headerN(c)
                    guard title.crossedBy(a, b) else { continue }
                    let box = clBox[c]
                    let x1 = title.maxX + 8 < box.maxX - 6 ? title.maxX + 8 : title.minX - 8
                    guard x1 > box.minX + 6 else { continue }
                    let headerTop = flow == .down ? header.minY : header.maxY
                    let headerBottom = flow == .down ? header.maxY : header.minY
                    let down = b.y > a.y
                    let outside = headerTop + (headerTop < headerBottom ? -8 : 8)
                    let inside = headerBottom + (headerBottom > headerTop ? 7 : -7)
                    let (ya, yb) = (flow == .down) == down ? (outside, inside) : (inside, outside)
                    guard (ya - a.y) * (b.y - ya) > 0, (yb - a.y) * (b.y - yb) > 0 else {
                        // The vertical turns inside the band (an inner segment between two horizontals): move the
                        // whole segment sideways past the title instead (step 5: the label fix made
                        // `flowchart-side-by-side-subgraphs` route one this way).
                        guard k >= 2, k + 1 < pts.count else { continue }
                        for x in [x1, title.minX - 8] where x > box.minX + 6 && x < box.maxX - 6 {
                            var moved = pts
                            moved[k - 1].x = x
                            moved[k].x = x
                            let candidate = dlSimplify(moved)
                            if candidate.count >= 2, routeIsClean(candidate, d),
                               !zip(candidate, candidate.dropFirst()).contains(where: { title.crossedBy($0, $1) }) {
                                pts = candidate
                                changed = true
                                break
                            }
                        }
                        if changed { break }
                        continue
                    }
                    let replacement = [a, DLPoint(x: a.x, y: ya), DLPoint(x: x1, y: ya), DLPoint(x: x1, y: yb), DLPoint(x: a.x, y: yb), b]
                    let candidate = dlSimplify(Array(pts[..<(k - 1)]) + replacement + Array(pts[(k + 1)...]))
                    if candidate.count >= 2, routeIsClean(candidate, d) {
                        pts = candidate
                        changed = true
                    }
                    break
                }
                if changed { break }
            }
        }
        return pts
    }

    func fallbackRoute(_ d: Int) -> [DLPoint] {
        let draft = drafts[d]
        let ub = endBox(draft.upper), lb = endBox(draft.lower)
        let a = DLPoint(x: ub.midX, y: ub.maxY), b = DLPoint(x: lb.midX, y: lb.minY)
        let mid = (a.y + b.y) / 2
        return dlSimplify([a, DLPoint(x: a.x, y: mid), DLPoint(x: b.x, y: mid), b])
    }

    // MARK: Result

    func result() -> DLResult {
        var r = DLResult()
        for (i, id) in leafIDs.enumerated() { r.boxes[id] = flow.fromN(leafBox[i]) }
        for (c, id) in clIDs.enumerated() where clBox[c].w > 0 { r.boxes[id] = flow.fromN(clBox[c]) }
        for draft in drafts {
            let e = draft.edge
            var pts = draft.route
            if draft.reversed { pts.reverse() }
            r.routes[edges[e].spec.id] = pts.map(flow.fromN)
        }
        for (e, state) in edges.enumerated() {
            if state.isSelf, let pts = selfRoutes[e] { r.routes[state.spec.id] = pts.map(flow.fromN) }
            if let l = state.label, state.spec.mode != .none { r.labels[state.spec.id] = flow.fromN(l) }
        }
        return r
    }
}

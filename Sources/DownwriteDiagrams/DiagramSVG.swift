import Foundation

// The writers' SVG read back into draw operations (plan D5): what the editor card replays with CoreGraphics and CoreText.
//
// This is not an SVG or XML parser. It reads exactly the subset the writers in this module emit (the elements `svg defs
// marker g rect circle ellipse line polyline polygon path text tspan`, presentation attributes, `transform` with
// translate/scale/rotate, path commands `M L C Q Z`, the five XML entities and numeric references) and gives `nil` for
// anything else, so a writer change the card cannot draw shows up as a failing test, never as half a picture. Every
// inherited property and every transform is resolved here: an operation carries its final colours, its stroke and one
// matrix, and each marker reference becomes concrete arrowhead operations placed and turned at the end it decorates.

/// The picture's size in points (the root's `width` and `height`, which equal its view box).
public struct DiagramSize: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
}

public struct DiagramPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// An affine matrix: `x' = a·x + c·y + tx`, `y' = b·x + d·y + ty` (CoreGraphics' and SVG's layout).
public struct DiagramTransform: Equatable, Sendable {
    public var a, b, c, d, tx, ty: Double
    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }
    public static let identity = DiagramTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
    public var isIdentity: Bool { self == .identity }

    static func translate(_ x: Double, _ y: Double) -> DiagramTransform { .init(a: 1, b: 0, c: 0, d: 1, tx: x, ty: y) }
    static func scale(_ sx: Double, _ sy: Double) -> DiagramTransform { .init(a: sx, b: 0, c: 0, d: sy, tx: 0, ty: 0) }
    static func rotate(degrees: Double) -> DiagramTransform {
        let r = degrees * .pi / 180
        return .init(a: cos(r), b: sin(r), c: -sin(r), d: cos(r), tx: 0, ty: 0)
    }

    /// `self` applied after `inner` (an SVG transform list reads outer to inner, left to right).
    public func concatenating(_ inner: DiagramTransform) -> DiagramTransform {
        DiagramTransform(a: a * inner.a + c * inner.b, b: b * inner.a + d * inner.b,
                         c: a * inner.c + c * inner.d, d: b * inner.c + d * inner.d,
                         tx: a * inner.tx + c * inner.ty + tx, ty: b * inner.tx + d * inner.ty + ty)
    }

    public func apply(_ p: DiagramPoint) -> DiagramPoint {
        DiagramPoint(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty)
    }
}

public enum DiagramPathCommand: Equatable, Sendable {
    case move(DiagramPoint)
    case line(DiagramPoint)
    case quad(DiagramPoint, DiagramPoint)
    case cubic(DiagramPoint, DiagramPoint, DiagramPoint)
    case close
}

public enum DiagramGeometry: Equatable, Sendable {
    /// `rx`/`ry` resolved as SVG does (one given means both, each at most half the side).
    case rect(x: Double, y: Double, width: Double, height: Double, rx: Double, ry: Double)
    case circle(cx: Double, cy: Double, r: Double)
    case ellipse(cx: Double, cy: Double, rx: Double, ry: Double)
    case line(DiagramPoint, DiagramPoint)
    case polyline([DiagramPoint])
    case polygon([DiagramPoint])
    case path([DiagramPathCommand])
}

public enum DiagramLineJoin: Equatable, Sendable { case miter, round, bevel }
public enum DiagramLineCap: Equatable, Sendable { case butt, round, square }

/// How a shape is painted, every inherited property resolved. `nil` paints nothing.
public struct DiagramPaint: Equatable, Sendable {
    public var fill: DiagramColor?
    public var stroke: DiagramColor?
    public var strokeWidth: Double
    /// Even length, all values ≥ 0 and not all zero; empty for a solid line.
    public var dash: [Double]
    public var lineJoin: DiagramLineJoin
    public var lineCap: DiagramLineCap
    /// The element's own `opacity` (fill and stroke composited together, then faded).
    public var opacity: Double
}

/// A rectangle in the coordinates `transform` maps to the picture: a marker's viewport, outside which it is clipped.
public struct DiagramClip: Equatable, Sendable {
    public var x, y, width, height: Double
    public var transform: DiagramTransform
}

public struct DiagramShape: Equatable, Sendable {
    public var geometry: DiagramGeometry
    public var paint: DiagramPaint
    /// From the shape's own coordinates to the picture's.
    public var transform: DiagramTransform
    public var clip: DiagramClip?
    /// Drawn for a `marker-start`/`marker-end` reference (an arrowhead, a diamond), not for an element of its own.
    public var isMarker: Bool
}

public enum DiagramFontFamily: Equatable, Sendable { case sans, mono }
public enum DiagramTextAnchor: Equatable, Sendable { case start, middle, end }
public enum DiagramTextDecoration: Equatable, Sendable { case none, underline, lineThrough }

/// A run of text in one style. Runs of a `DiagramText` follow each other along the line.
public struct DiagramTextSpan: Equatable, Sendable {
    public var text: String
    /// The baseline (the SVG's `y` with every `dy` applied).
    public var y: Double
    public var fill: DiagramColor?
    public var fontSize: Double
    public var fontWeight: Int
    public var italic: Bool
    public var family: DiagramFontFamily
    public var decoration: DiagramTextDecoration
}

/// One text chunk: runs that start at `x` and are placed together by `anchor` (a `<tspan x=…>` starts a new chunk).
public struct DiagramText: Equatable, Sendable {
    public var x: Double
    public var anchor: DiagramTextAnchor
    public var spans: [DiagramTextSpan]
    public var transform: DiagramTransform
    public var opacity: Double
    /// The first run's baseline.
    public var y: Double { spans.first?.y ?? 0 }
    public var string: String { spans.map(\.text).joined() }
}

public enum DiagramDrawOp: Equatable, Sendable {
    case shape(DiagramShape)
    case text(DiagramText)
}

/// A picture as draw operations, in painting order.
public struct DiagramDrawing: Equatable, Sendable {
    public var size: DiagramSize
    public var ops: [DiagramDrawOp]
}

public enum DiagramSVG {
    /// The writers' SVG as draw operations; `nil` if anything in it is outside the subset (no partial drawing).
    public static func parse(_ svg: String) -> DiagramDrawing? {
        var text = svg
        return text.withUTF8 { bytes in
            var reader = Reader(bytes)
            return reader.run()
        }
    }
}

// MARK: - The reader

private struct Style {
    var fill: DiagramColor? = DiagramColor(red: 0, green: 0, blue: 0)
    var stroke: DiagramColor?
    var strokeWidth = 1.0
    var dash: [Double] = []
    var lineJoin = DiagramLineJoin.miter
    var lineCap = DiagramLineCap.butt
    var fontSize = 16.0
    var fontWeight = 400
    var italic = false
    var family = DiagramFontFamily.sans
    var anchor = DiagramTextAnchor.start
    var decoration = DiagramTextDecoration.none
}

private struct Marker {
    var width = 3.0, height = 3.0, refX = 0.0, refY = 0.0
    /// nil: `auto`; a number: a fixed angle.
    var angle: Double?
    var reverseAtStart = false
    var userSpace = false
    var shapes: [DiagramShape] = []
}

/// A shape waiting for its markers (defined anywhere in the SVG) to be resolved.
private enum Pending {
    case op(DiagramDrawOp)
    case marked(DiagramShape, start: String?, end: String?)
}

private enum Name: String {
    case svg, defs, marker, g, rect, circle, ellipse, line, polyline, polygon, path, text, tspan
    static let table: [String: Name] = {
        var t: [String: Name] = [:]
        for n in [Name.svg, .defs, .marker, .g, .rect, .circle, .ellipse, .line, .polyline, .polygon, .path, .text, .tspan] { t[n.rawValue] = n }
        return t
    }()
}

/// Every attribute the subset knows; any other name ends the read.
private enum Key: String, CaseIterable {
    case xmlns, viewBox, width, height, id, x, y, dy, x1, y1, x2, y2, cx, cy, r, rx, ry, points, d, transform, opacity
    case fill, stroke, strokeWidth = "stroke-width", strokeDasharray = "stroke-dasharray", strokeLinejoin = "stroke-linejoin"
    case strokeLinecap = "stroke-linecap", fontSize = "font-size", fontWeight = "font-weight", fontStyle = "font-style"
    case fontFamily = "font-family", textAnchor = "text-anchor", textDecoration = "text-decoration"
    case markerStart = "marker-start", markerEnd = "marker-end", markerWidth, markerHeight, refX, refY, orient, markerUnits
    static let table: [String: Key] = Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0) })
}

/// An attribute value: where it sits in the input, and whether it holds a reference (`&…;`) to decode.
private struct Value {
    var lo: Int
    var hi: Int
    var hasReference: Bool
}

private struct SVGAttribute {
    var key: Key
    var value: Value
}

private struct Tag {
    var name: Name
    var attributes: [SVGAttribute]
    var selfClosing: Bool
}

private struct Failure: Error {}

private struct Reader {
    let bytes: UnsafeBufferPointer<UInt8>
    var i = 0

    var pending: [Pending] = []
    var markers: [String: Marker] = [:]
    /// The marker whose content is being read.
    var openMarker: Marker?
    var ids = Set<String>()
    var size = DiagramSize(width: 0, height: 0)

    init(_ bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

    mutating func run() -> DiagramDrawing? {
        do {
            skipWhitespace()
            guard let root = try readTag(), root.name == .svg, !root.selfClosing else { return nil }
            try readRoot(root)
            try readChildren(of: .svg, style: Style(), transform: .identity, context: .body)
            skipWhitespace()
            guard i == bytes.count else { return nil }
            return DiagramDrawing(size: size, ops: try resolveMarkers())
        } catch {
            return nil
        }
    }

    // MARK: Elements

    enum Context { case body, defs, marker }

    mutating func readRoot(_ tag: Tag) throws {
        var w: Double?, h: Double?, vb: [Double]?
        var xmlns = false
        for a in tag.attributes {
            let v = a.value
            switch a.key {
            case .xmlns: guard try string(v) == "http://www.w3.org/2000/svg" else { throw Failure() }; xmlns = true
            case .width: w = try number(v)
            case .height: h = try number(v)
            case .viewBox: vb = try numbers(v)
            default: throw Failure()
            }
        }
        guard xmlns, let w, let h, let vb, vb.count == 4, vb[0] == 0, vb[1] == 0,
              abs(vb[2] - w) < 0.01, abs(vb[3] - h) < 0.01, w > 0, h > 0 else { throw Failure() }
        size = DiagramSize(width: w, height: h)
    }

    /// Reads the content of `parent` up to its closing tag.
    mutating func readChildren(of parent: Name, style: Style, transform: DiagramTransform, context: Context) throws {
        while true {
            try skipCharacterData()
            guard i < bytes.count else { throw Failure() }
            if peekClose() {
                try expectClose(parent)
                return
            }
            guard let tag = try readTag() else { throw Failure() }
            try element(tag, style: style, transform: transform, context: context)
        }
    }

    mutating func element(_ tag: Tag, style: Style, transform: DiagramTransform, context: Context) throws {
        switch tag.name {
        case .defs:
            guard context == .body, tag.attributes.isEmpty else { throw Failure() }
            if !tag.selfClosing { try readChildren(of: .defs, style: style, transform: transform, context: .defs) }
        case .marker:
            guard context == .defs else { throw Failure() }
            var m = Marker()
            var id: String?
            for a in tag.attributes {
                let v = a.value
                switch a.key {
                case .id: id = try identifier(v)
                case .markerWidth: m.width = try number(v)
                case .markerHeight: m.height = try number(v)
                case .refX: m.refX = try number(v)
                case .refY: m.refY = try number(v)
                case .orient:
                    switch try string(v) {
                    case "auto": m.angle = nil
                    case "auto-start-reverse": m.angle = nil; m.reverseAtStart = true
                    default: m.angle = try number(v)
                    }
                case .markerUnits:
                    switch try string(v) {
                    case "strokeWidth": m.userSpace = false
                    case "userSpaceOnUse": m.userSpace = true
                    default: throw Failure()
                    }
                default: throw Failure()
                }
            }
            guard let id, openMarker == nil else { throw Failure() }
            if !tag.selfClosing {
                openMarker = m
                try readChildren(of: .marker, style: Style(), transform: .identity, context: .marker)
                m = openMarker ?? m
                openMarker = nil
            }
            guard markers[id] == nil, ids.insert(id).inserted else { throw Failure() }
            markers[id] = m
        case .g:
            guard context == .body else { throw Failure() }
            var s = style
            var t = transform
            for a in tag.attributes {
                let v = a.value
                switch a.key {
                case .id: try register(v)
                case .transform: t = t.concatenating(try transformList(v))
                case .opacity: guard try number(v) == 1 else { throw Failure() }      // (group opacity is not in the subset)
                default: try presentation(a.key, v, into: &s)
                }
            }
            if !tag.selfClosing { try readChildren(of: .g, style: s, transform: t, context: .body) }
        case .rect, .circle, .ellipse, .line, .polyline, .polygon, .path:
            guard context != .defs else { throw Failure() }
            let (shape, start, end) = try readShape(tag, style: style, transform: transform, allowMarkers: context == .body)
            if !tag.selfClosing {
                try skipCharacterData()
                guard peekClose() else { throw Failure() }
                try expectClose(tag.name)
            }
            if context == .marker {
                openMarker?.shapes.append(shape)
            } else if start != nil || end != nil {
                pending.append(.marked(shape, start: start, end: end))
            } else {
                pending.append(.op(.shape(shape)))
            }
        case .text:
            guard context == .body else { throw Failure() }
            try readText(tag, style: style, transform: transform)
        case .svg, .tspan:
            throw Failure()
        }
    }

    mutating func register(_ v: Value) throws {
        guard ids.insert(try identifier(v)).inserted else { throw Failure() }
    }

    func identifier(_ v: Value) throws -> String {
        guard !v.hasReference, v.hi > v.lo, isLetter(bytes[v.lo]) else { throw Failure() }
        for k in v.lo..<v.hi {
            let b = bytes[k]
            guard isLetter(b) || isDigit(b) || b == 0x2D || b == 0x5F else { throw Failure() }
        }
        return try string(v)
    }

    // MARK: Shapes

    mutating func readShape(_ tag: Tag, style: Style, transform: DiagramTransform, allowMarkers: Bool) throws
        -> (DiagramShape, String?, String?) {
        var s = style
        var t = transform
        var opacity = 1.0
        var start: String?, end: String?
        // Geometry attributes by slot: x y width height rx ry / cx cy r / x1 y1 x2 y2.
        var g0: Double?, g1: Double?, g2: Double?, g3: Double?, g4: Double?, g5: Double?
        var pointList: [DiagramPoint]?
        var commands: [DiagramPathCommand]?
        let kind = tag.name
        let markable = allowMarkers && (kind == .line || kind == .polyline || kind == .path)
        for a in tag.attributes {
            let v = a.value
            switch kind {
            case .rect:
                switch a.key {
                case .x: g0 = try number(v); continue
                case .y: g1 = try number(v); continue
                case .width: g2 = try number(v); continue
                case .height: g3 = try number(v); continue
                case .rx: g4 = try number(v); continue
                case .ry: g5 = try number(v); continue
                default: break
                }
            case .circle:
                switch a.key {
                case .cx: g0 = try number(v); continue
                case .cy: g1 = try number(v); continue
                case .r: g2 = try number(v); continue
                default: break
                }
            case .ellipse:
                switch a.key {
                case .cx: g0 = try number(v); continue
                case .cy: g1 = try number(v); continue
                case .rx: g4 = try number(v); continue
                case .ry: g5 = try number(v); continue
                default: break
                }
            case .line:
                switch a.key {
                case .x1: g0 = try number(v); continue
                case .y1: g1 = try number(v); continue
                case .x2: g2 = try number(v); continue
                case .y2: g3 = try number(v); continue
                default: break
                }
            default: break
            }
            switch a.key {
            case .id: try register(v)
            case .transform: t = t.concatenating(try transformList(v))
            case .opacity: opacity = try fraction(v)
            case .points where kind == .polyline || kind == .polygon: pointList = try points(v)
            case .d where kind == .path: commands = try path(v)
            case .markerStart where markable: start = try markerReference(v)
            case .markerEnd where markable: end = try markerReference(v)
            case .fill, .stroke, .strokeWidth, .strokeDasharray, .strokeLinejoin, .strokeLinecap: try presentation(a.key, v, into: &s)
            default: throw Failure()
            }
        }
        let geometry: DiagramGeometry
        switch kind {
        case .rect:
            let w = g2 ?? 0, h = g3 ?? 0
            guard w >= 0, h >= 0 else { throw Failure() }
            var rx = g4, ry = g5
            if rx == nil { rx = ry }
            if ry == nil { ry = rx }
            guard (rx ?? 0) >= 0, (ry ?? 0) >= 0 else { throw Failure() }
            geometry = .rect(x: g0 ?? 0, y: g1 ?? 0, width: w, height: h, rx: min(rx ?? 0, w / 2), ry: min(ry ?? 0, h / 2))
        case .circle:
            guard (g2 ?? 0) >= 0 else { throw Failure() }
            geometry = .circle(cx: g0 ?? 0, cy: g1 ?? 0, r: g2 ?? 0)
        case .ellipse:
            guard (g4 ?? 0) >= 0, (g5 ?? 0) >= 0 else { throw Failure() }
            geometry = .ellipse(cx: g0 ?? 0, cy: g1 ?? 0, rx: g4 ?? 0, ry: g5 ?? 0)
        case .line:
            geometry = .line(DiagramPoint(g0 ?? 0, g1 ?? 0), DiagramPoint(g2 ?? 0, g3 ?? 0))
        case .polyline: guard let pointList else { throw Failure() }; geometry = .polyline(pointList)
        case .polygon: guard let pointList else { throw Failure() }; geometry = .polygon(pointList)
        default: guard let commands else { throw Failure() }; geometry = .path(commands)
        }
        let paint = DiagramPaint(fill: s.fill, stroke: s.stroke, strokeWidth: s.strokeWidth, dash: s.dash,
                                 lineJoin: s.lineJoin, lineCap: s.lineCap, opacity: opacity)
        return (DiagramShape(geometry: geometry, paint: paint, transform: t, clip: nil, isMarker: false), start, end)
    }

    func markerReference(_ v: Value) throws -> String? {
        let text = try string(v)
        if text == "none" { return nil }
        guard text.hasPrefix("url(#"), text.hasSuffix(")") else { throw Failure() }
        return try identifier(Value(lo: v.lo + 5, hi: v.hi - 1, hasReference: false))
    }

    // MARK: Text

    mutating func readText(_ tag: Tag, style: Style, transform: DiagramTransform) throws {
        var s = style
        var t = transform
        var opacity = 1.0
        var x = 0.0, y = 0.0
        var dy: Value?
        for a in tag.attributes {
            let v = a.value
            switch a.key {
            case .id: try register(v)
            case .x: x = try number(v)
            case .y: y = try number(v)
            case .dy: dy = v
            case .transform: t = t.concatenating(try transformList(v))
            case .opacity: opacity = try fraction(v)
            case .fill, .fontSize, .fontWeight, .fontStyle, .fontFamily, .textAnchor, .textDecoration: try presentation(a.key, v, into: &s)
            default: throw Failure()
            }
        }
        var layout = TextLayout(x: x, y: y, pendingDy: try dy.map { try length($0, fontSize: s.fontSize) } ?? 0,
                                anchor: s.anchor, transform: t, opacity: opacity)
        if !tag.selfClosing {
            while true {
                layout.append(try readCharacterData(), style: s)
                guard i < bytes.count else { throw Failure() }
                if peekClose() {
                    try expectClose(.text)
                    break
                }
                guard let child = try readTag(), child.name == .tspan else { throw Failure() }
                var ts = s
                var tx: Double?, ty: Double?, rawDy: Value?
                for a in child.attributes {
                    let v = a.value
                    switch a.key {
                    case .x: tx = try number(v)
                    case .y: ty = try number(v)
                    case .dy: rawDy = v
                    case .fill, .fontSize, .fontWeight, .fontStyle, .fontFamily, .textDecoration, .textAnchor:
                        try presentation(a.key, v, into: &ts)
                    default: throw Failure()
                    }
                }
                // (`dy` in em is relative to the tspan's own font size, which any of its attributes may set.)
                let tdy = try rawDy.map { try length($0, fontSize: ts.fontSize) }
                layout.startSpan(x: tx, y: ty, dy: tdy, anchor: ts.anchor)
                if !child.selfClosing {
                    layout.append(try readCharacterData(), style: ts)
                    guard peekClose() else { throw Failure() }
                    try expectClose(.tspan)
                }
            }
        }
        for chunk in layout.finish() { pending.append(.op(.text(chunk))) }
    }

    /// SVG's text positioning for the subset: absolute `x` starts a chunk, `y` sets and `dy` shifts the baseline of the
    /// next character drawn, and white space is handled as `xml:space="default"` does (line breaks dropped, tabs to
    /// spaces, runs collapsed across the whole element, leading and trailing space removed).
    struct TextLayout {
        var chunks: [DiagramText] = []
        var current: DiagramText
        var curY: Double
        var pendingDy: Double
        var lastWasSpace = true
        let transform: DiagramTransform
        let opacity: Double

        init(x: Double, y: Double, pendingDy: Double, anchor: DiagramTextAnchor, transform: DiagramTransform, opacity: Double) {
            current = DiagramText(x: x, anchor: anchor, spans: [], transform: transform, opacity: opacity)
            curY = y
            self.pendingDy = pendingDy
            self.transform = transform
            self.opacity = opacity
        }

        mutating func startSpan(x: Double?, y: Double?, dy: Double?, anchor: DiagramTextAnchor) {
            if let x {
                if !current.spans.isEmpty { chunks.append(current) }
                current = DiagramText(x: x, anchor: anchor, spans: [], transform: transform, opacity: opacity)
            }
            if let y { curY = y }
            if let dy { pendingDy = dy }
        }

        mutating func append(_ raw: String, style: Style) {
            guard !raw.isEmpty else { return }
            var text = ""
            for scalar in raw.unicodeScalars {
                switch scalar {
                case "\n", "\r": continue
                case " ", "\t":
                    if lastWasSpace { continue }
                    text.append(" ")
                    lastWasSpace = true
                default:
                    text.unicodeScalars.append(scalar)
                    lastWasSpace = false
                }
            }
            guard !text.isEmpty else { return }
            if pendingDy != 0 { curY += pendingDy; pendingDy = 0 }
            let span = DiagramTextSpan(text: text, y: curY, fill: style.fill, fontSize: style.fontSize, fontWeight: style.fontWeight,
                                       italic: style.italic, family: style.family, decoration: style.decoration)
            current.spans.append(span)
        }

        mutating func finish() -> [DiagramText] {
            if !current.spans.isEmpty { chunks.append(current) }
            // The trailing space of the element goes.
            while let c = chunks.indices.last {
                guard let s = chunks[c].spans.indices.last else { chunks.removeLast(); continue }
                if chunks[c].spans[s].text.hasSuffix(" ") { chunks[c].spans[s].text.removeLast() }
                if chunks[c].spans[s].text.isEmpty { chunks[c].spans.removeLast(); continue }
                break
            }
            return chunks
        }
    }

    // MARK: Markers

    func resolveMarkers() throws -> [DiagramDrawOp] {
        var out: [DiagramDrawOp] = []
        out.reserveCapacity(pending.count + 8)
        for item in pending {
            switch item {
            case .op(let op): out.append(op)
            case .marked(let shape, let start, let end):
                out.append(.shape(shape))
                guard let ends = Self.ends(of: shape.geometry) else { throw Failure() }
                if let start {
                    guard let m = markers[start] else { throw Failure() }
                    out += Self.place(m, at: ends.start, angle: m.angle ?? (ends.startAngle + (m.reverseAtStart ? 180 : 0)), on: shape)
                }
                if let end {
                    guard let m = markers[end] else { throw Failure() }
                    out += Self.place(m, at: ends.end, angle: m.angle ?? ends.endAngle, on: shape)
                }
            }
        }
        return out
    }

    static func place(_ m: Marker, at p: DiagramPoint, angle: Double, on shape: DiagramShape) -> [DiagramDrawOp] {
        let k = m.userSpace ? 1 : shape.paint.strokeWidth
        // Marker space → the shape's space: to the vertex, turned, scaled by the stroke width, the reference point at the vertex.
        let local = DiagramTransform.translate(p.x, p.y).concatenating(.rotate(degrees: angle))
            .concatenating(.scale(k, k)).concatenating(.translate(-m.refX, -m.refY))
        let toPicture = shape.transform.concatenating(local)
        let clip = DiagramClip(x: 0, y: 0, width: m.width, height: m.height, transform: toPicture)
        return m.shapes.map { child in
            var c = child
            c.transform = toPicture.concatenating(child.transform)
            c.clip = clip
            c.isMarker = true
            return .shape(c)
        }
    }

    /// The first and last vertex of a markable shape and the direction of the path there, in degrees.
    static func ends(of geometry: DiagramGeometry) -> (start: DiagramPoint, startAngle: Double, end: DiagramPoint, endAngle: Double)? {
        var pts: [DiagramPoint] = []
        switch geometry {
        case .line(let a, let b): pts = [a, b]
        case .polyline(let p): pts = p
        case .path(let commands):
            // Curves are oriented by their control points.
            var first: DiagramPoint?, last: DiagramPoint?, subpathStart: DiagramPoint?
            var startOut: DiagramPoint?, endIn: DiagramPoint?
            for cmd in commands {
                switch cmd {
                case .move(let p): if first == nil { first = p }; subpathStart = p; last = p
                case .line(let p):
                    if startOut == nil, let l = last, l != p { startOut = p }
                    endIn = last; last = p
                case .quad(let c, let p):
                    if startOut == nil { startOut = c != last ? c : p }
                    endIn = c != p ? c : last; last = p
                case .cubic(let c1, let c2, let p):
                    if startOut == nil { startOut = c1 != last ? c1 : (c2 != last ? c2 : p) }
                    endIn = c2 != p ? c2 : (c1 != p ? c1 : last); last = p
                case .close:
                    if let s = subpathStart { endIn = last; last = s }
                }
            }
            guard let first, let last else { return nil }
            let sa = startOut.map { angle(from: first, to: $0) } ?? 0
            let ea = endIn.map { angle(from: $0, to: last) } ?? sa
            return (first, sa, last, ea)
        default: return nil
        }
        guard let first = pts.first, let last = pts.last else { return nil }
        // A zero-length segment has no direction: take the nearest one that has.
        let sa = pts.dropFirst().first(where: { $0 != first }).map { angle(from: first, to: $0) } ?? 0
        var ea = sa
        if pts.count > 1 {
            var j = pts.count - 2
            while j >= 0, pts[j] == last { j -= 1 }
            if j >= 0 { ea = angle(from: pts[j], to: last) }
        }
        return (first, sa, last, ea)
    }

    static func angle(from a: DiagramPoint, to b: DiagramPoint) -> Double {
        atan2(b.y - a.y, b.x - a.x) * 180 / .pi
    }

    // MARK: Presentation attributes

    func presentation(_ k: Key, _ v: Value, into s: inout Style) throws {
        switch k {
        case .fill: s.fill = try paint(v)
        case .stroke: s.stroke = try paint(v)
        case .strokeWidth:
            let w = try number(v)
            guard w >= 0 else { throw Failure() }
            s.strokeWidth = w
        case .strokeDasharray:
            if try string(v) == "none" { s.dash = []; break }
            var d = try numbers(v)
            guard !d.isEmpty, d.allSatisfy({ $0 >= 0 }) else { throw Failure() }
            if d.allSatisfy({ $0 == 0 }) { d = [] } else if d.count % 2 == 1 { d += d }
            s.dash = d
        case .strokeLinejoin:
            switch try string(v) {
            case "miter": s.lineJoin = .miter
            case "round": s.lineJoin = .round
            case "bevel": s.lineJoin = .bevel
            default: throw Failure()
            }
        case .strokeLinecap:
            switch try string(v) {
            case "butt": s.lineCap = .butt
            case "round": s.lineCap = .round
            case "square": s.lineCap = .square
            default: throw Failure()
            }
        case .fontSize:
            let size = try number(v)
            guard size > 0 else { throw Failure() }
            s.fontSize = size
        case .fontWeight:
            let w = try string(v)
            switch w {
            case "normal": s.fontWeight = 400
            case "bold": s.fontWeight = 700
            default:
                guard w.utf8.count == 3, let n = Int(w), n % 100 == 0, (100...900).contains(n) else { throw Failure() }
                s.fontWeight = n
            }
        case .fontStyle:
            switch try string(v) {
            case "normal": s.italic = false
            case "italic", "oblique": s.italic = true
            default: throw Failure()
            }
        case .fontFamily:
            switch try string(v) {
            case SVGWriter.sansFamily: s.family = .sans
            case SVGWriter.monoFamily: s.family = .mono
            default: throw Failure()
            }
        case .textAnchor:
            switch try string(v) {
            case "start": s.anchor = .start
            case "middle": s.anchor = .middle
            case "end": s.anchor = .end
            default: throw Failure()
            }
        case .textDecoration:
            switch try string(v) {
            case "none": s.decoration = .none
            case "underline": s.decoration = .underline
            case "line-through": s.decoration = .lineThrough
            default: throw Failure()
            }
        default:
            throw Failure()
        }
    }

    /// `#rrggbb` or `none`.
    func paint(_ v: Value) throws -> DiagramColor? {
        if v.hi - v.lo == 4, bytes[v.lo] == 0x6E, bytes[v.lo + 1] == 0x6F, bytes[v.lo + 2] == 0x6E, bytes[v.lo + 3] == 0x65 { return nil }
        guard v.hi - v.lo == 7, bytes[v.lo] == 0x23 else { throw Failure() }
        func byte(_ k: Int) throws -> UInt8 {
            guard let hi = Self.hexValue(bytes[k]), let lo = Self.hexValue(bytes[k + 1]) else { throw Failure() }
            return hi << 4 | lo
        }
        return DiagramColor(red: try byte(v.lo + 1), green: try byte(v.lo + 3), blue: try byte(v.lo + 5))
    }

    static func hexValue(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: return b - 0x30
        case 0x61...0x66: return b - 0x61 + 10
        case 0x41...0x46: return b - 0x41 + 10
        default: return nil
        }
    }

    // MARK: Values

    func scanner(_ v: Value) throws -> NumberScanner {
        guard !v.hasReference else { throw Failure() }
        return NumberScanner(bytes, from: v.lo, to: v.hi)
    }

    func number(_ v: Value) throws -> Double {
        var s = try scanner(v)
        guard let n = s.next(), s.atEnd else { throw Failure() }
        return n
    }

    /// Numbers separated by white space and/or one comma.
    func numbers(_ v: Value) throws -> [Double] {
        var s = try scanner(v)
        var out: [Double] = []
        while !s.atEnd {
            guard let n = s.next() else { throw Failure() }
            out.append(n)
        }
        return out
    }

    func fraction(_ v: Value) throws -> Double {
        let n = try number(v)
        guard (0...1).contains(n) else { throw Failure() }
        return n
    }

    /// A number, or a number of em (relative to `fontSize`).
    func length(_ v: Value, fontSize: Double) throws -> Double {
        if v.hi - v.lo > 2, bytes[v.hi - 2] == 0x65, bytes[v.hi - 1] == 0x6D {
            return try number(Value(lo: v.lo, hi: v.hi - 2, hasReference: v.hasReference)) * fontSize
        }
        return try number(v)
    }

    func points(_ v: Value) throws -> [DiagramPoint] {
        var s = try scanner(v)
        var out: [DiagramPoint] = []
        while !s.atEnd {
            guard let x = s.next(), let y = s.next() else { throw Failure() }
            out.append(DiagramPoint(x, y))
        }
        guard !out.isEmpty else { throw Failure() }
        return out
    }

    func path(_ v: Value) throws -> [DiagramPathCommand] {
        var s = try scanner(v)
        var out: [DiagramPathCommand] = []
        var command: UInt8 = 0
        func point(_ s: inout NumberScanner) throws -> DiagramPoint {
            guard let x = s.next(), let y = s.next() else { throw Failure() }
            return DiagramPoint(x, y)
        }
        while true {
            s.skipSeparators()
            guard let b = s.peek() else { break }
            // M L C Q Z, absolute only.
            if b == 0x4D || b == 0x4C || b == 0x43 || b == 0x51 || b == 0x5A {
                s.advance()
                command = b
                if b == 0x5A { out.append(.close); command = 0; continue }
            } else if command == 0 {
                throw Failure()
            }
            switch command {
            case 0x4D: out.append(.move(try point(&s))); command = 0x4C      // (pairs after M are lines)
            case 0x4C: out.append(.line(try point(&s)))
            case 0x51: out.append(.quad(try point(&s), try point(&s)))
            case 0x43: out.append(.cubic(try point(&s), try point(&s), try point(&s)))
            default: throw Failure()
            }
        }
        guard case .move = out.first else { throw Failure() }
        return out
    }

    /// `translate(x[,y])`, `scale(s[,t])` and `rotate(a[,cx,cy])`, applied left to right.
    func transformList(_ v: Value) throws -> DiagramTransform {
        var m = DiagramTransform.identity
        var rest = Substring(try string(v))
        while true {
            rest = rest.drop(while: { $0 == " " || $0 == "," })
            if rest.isEmpty { break }
            guard let open = rest.firstIndex(of: "("), let close = rest.firstIndex(of: ")"), open < close else { throw Failure() }
            let name = rest[..<open].trimmingCharacters(in: .whitespaces)
            var argText = String(rest[rest.index(after: open)..<close])
            let parsed: [Double]? = argText.withUTF8 { buf in
                var s = NumberScanner(buf, from: 0, to: buf.count)
                var out: [Double] = []
                while !s.atEnd {
                    guard let n = s.next() else { return nil }
                    out.append(n)
                }
                return out
            }
            guard let args = parsed else { throw Failure() }
            switch (name, args.count) {
            case ("translate", 1): m = m.concatenating(.translate(args[0], 0))
            case ("translate", 2): m = m.concatenating(.translate(args[0], args[1]))
            case ("scale", 1): m = m.concatenating(.scale(args[0], args[0]))
            case ("scale", 2): m = m.concatenating(.scale(args[0], args[1]))
            case ("rotate", 1): m = m.concatenating(.rotate(degrees: args[0]))
            case ("rotate", 3):
                m = m.concatenating(.translate(args[1], args[2])).concatenating(.rotate(degrees: args[0]))
                    .concatenating(.translate(-args[1], -args[2]))
            default: throw Failure()
            }
            rest = rest[rest.index(after: close)...]
        }
        return m
    }

    // MARK: Lexing

    func isLetter(_ b: UInt8) -> Bool { (b | 0x20) >= 0x61 && (b | 0x20) <= 0x7A }
    func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
    func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x0A || b == 0x09 || b == 0x0D }

    /// `</` at the read position.
    func peekClose() -> Bool { i + 1 < bytes.count && bytes[i] == 0x3C && bytes[i + 1] == 0x2F }

    mutating func skipWhitespace() { while i < bytes.count, isSpace(bytes[i]) { i += 1 } }

    mutating func readName() -> String {
        let start = i
        while i < bytes.count, isLetter(bytes[i]) || isDigit(bytes[i]) || bytes[i] == 0x2D { i += 1 }
        return String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self)
    }

    /// `</name>` at the read position.
    mutating func expectClose(_ name: Name) throws {
        guard peekClose() else { throw Failure() }
        i += 2
        guard Name.table[readName()] == name else { throw Failure() }
        skipWhitespace()
        guard i < bytes.count, bytes[i] == 0x3E else { throw Failure() }
        i += 1
    }

    /// Only white space may stand between elements outside `<text>`.
    mutating func skipCharacterData() throws {
        while i < bytes.count, bytes[i] != 0x3C {
            guard isSpace(bytes[i]) else { throw Failure() }
            i += 1
        }
    }

    /// Character data up to the next tag, references decoded.
    mutating func readCharacterData() throws -> String {
        let start = i
        var reference = false
        while i < bytes.count, bytes[i] != 0x3C {
            guard bytes[i] != 0x3E else { throw Failure() }
            if bytes[i] == 0x26 { reference = true }
            i += 1
        }
        return try string(Value(lo: start, hi: i, hasReference: reference))
    }

    /// An opening or self-closing tag at the read position (comments, declarations and processing instructions are not
    /// in the subset).
    mutating func readTag() throws -> Tag? {
        guard i < bytes.count, bytes[i] == 0x3C else { return nil }
        i += 1
        guard let name = Name.table[readName()] else { throw Failure() }
        var attributes: [SVGAttribute] = []
        attributes.reserveCapacity(8)
        while true {
            let hadSpace = i < bytes.count && isSpace(bytes[i])
            skipWhitespace()
            guard i < bytes.count else { throw Failure() }
            if bytes[i] == 0x3E { i += 1; return Tag(name: name, attributes: attributes, selfClosing: false) }
            if bytes[i] == 0x2F, i + 1 < bytes.count, bytes[i + 1] == 0x3E { i += 2; return Tag(name: name, attributes: attributes, selfClosing: true) }
            guard hadSpace, let key = Key.table[readName()], i < bytes.count, bytes[i] == 0x3D,
                  !attributes.contains(where: { $0.key == key }) else { throw Failure() }
            i += 1
            guard i < bytes.count, bytes[i] == 0x22 || bytes[i] == 0x27 else { throw Failure() }
            let quote = bytes[i]
            i += 1
            let start = i
            var reference = false
            while i < bytes.count, bytes[i] != quote {
                guard bytes[i] != 0x3C else { throw Failure() }
                if bytes[i] == 0x26 { reference = true }
                i += 1
            }
            guard i < bytes.count else { throw Failure() }
            attributes.append(SVGAttribute(key: key, value: Value(lo: start, hi: i, hasReference: reference)))
            i += 1
        }
    }

    /// The value's text: `&amp; &lt; &gt; &quot; &apos;` and numeric references decoded; any other `&` is outside the
    /// subset.
    func string(_ v: Value) throws -> String {
        let slice = UnsafeBufferPointer(rebasing: bytes[v.lo..<v.hi])
        guard v.hasReference else { return String(decoding: slice, as: UTF8.self) }
        var out = [UInt8]()
        out.reserveCapacity(slice.count)
        var k = 0
        while k < slice.count {
            let b = slice[k]
            guard b == 0x26 else { out.append(b); k += 1; continue }
            var semi = k + 1
            while semi < slice.count, slice[semi] != 0x3B, semi - k <= 10 { semi += 1 }
            guard semi < slice.count, slice[semi] == 0x3B else { throw Failure() }
            let name = String(decoding: UnsafeBufferPointer(rebasing: slice[(k + 1)..<semi]), as: UTF8.self)
            switch name {
            case "amp": out.append(0x26)
            case "lt": out.append(0x3C)
            case "gt": out.append(0x3E)
            case "quot": out.append(0x22)
            case "apos": out.append(0x27)
            default:
                guard name.hasPrefix("#") else { throw Failure() }
                let digits = name.dropFirst()
                let value: UInt32?
                if digits.first == "x" || digits.first == "X" { value = UInt32(digits.dropFirst(), radix: 16) } else { value = UInt32(digits) }
                guard let value, value != 0, let scalar = Unicode.Scalar(value) else { throw Failure() }
                out += Array(String(Character(scalar)).utf8)
            }
            k = semi + 1
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// SVG numbers: an optional sign, digits with an optional fraction, an optional exponent; separated by white space and
/// at most one comma.
private struct NumberScanner {
    let u: UnsafeBufferPointer<UInt8>
    var i: Int
    let end: Int
    init(_ u: UnsafeBufferPointer<UInt8>, from: Int, to: Int) { self.u = u; i = from; end = to }

    var atEnd: Bool {
        var j = i
        while j < end, u[j] == 0x20 || u[j] == 0x0A || u[j] == 0x09 || u[j] == 0x0D || u[j] == 0x2C { j += 1 }
        return j == end
    }

    func peek() -> UInt8? { i < end ? u[i] : nil }
    mutating func advance() { i += 1 }

    mutating func skipSeparators() {
        var comma = false
        while i < end {
            let b = u[i]
            if b == 0x20 || b == 0x0A || b == 0x09 || b == 0x0D { i += 1; continue }
            if b == 0x2C, !comma { comma = true; i += 1; continue }
            break
        }
    }

    mutating func next() -> Double? {
        skipSeparators()
        var j = i
        var negative = false
        if j < end, u[j] == 0x2D || u[j] == 0x2B { negative = u[j] == 0x2D; j += 1 }
        var mantissa = 0.0
        var digits = 0
        while j < end, u[j] >= 0x30, u[j] <= 0x39 { mantissa = mantissa * 10 + Double(u[j] - 0x30); j += 1; digits += 1 }
        var scale = 0
        if j < end, u[j] == 0x2E {
            j += 1
            while j < end, u[j] >= 0x30, u[j] <= 0x39 { mantissa = mantissa * 10 + Double(u[j] - 0x30); j += 1; digits += 1; scale -= 1 }
        }
        guard digits > 0, digits <= 30 else { return nil }
        if j < end, u[j] == 0x65 || u[j] == 0x45 {
            var k = j + 1
            var expNegative = false
            if k < end, u[k] == 0x2D || u[k] == 0x2B { expNegative = u[k] == 0x2D; k += 1 }
            var e = 0, ed = 0
            while k < end, u[k] >= 0x30, u[k] <= 0x39, ed < 4 { e = e * 10 + Int(u[k] - 0x30); k += 1; ed += 1 }
            guard ed > 0 else { return nil }
            scale += expNegative ? -e : e
            j = k
        }
        i = j
        var value = scale == 0 ? mantissa : (scale < 0 ? mantissa / pow(10, Double(-scale)) : mantissa * pow(10, Double(scale)))
        if negative { value = -value }
        return value.isFinite ? value : nil
    }
}

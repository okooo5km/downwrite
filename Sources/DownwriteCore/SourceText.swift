import Foundation

/// UTF-16 view of a document with a line table. cmark reports positions as (line, UTF-8 column);
/// AppKit wants UTF-16 offsets — this type bridges the two.
struct SourceText {
    let units: [UInt16]
    /// UTF-16 offset of each line start. A trailing terminator yields a final empty line.
    private(set) var lineStarts: [Int] = [0]
    /// End of each line's content (excluding terminator).
    private(set) var lineContentEnds: [Int] = []
    /// End of each line including its terminator (== next start).
    private(set) var lineEnds: [Int] = []
    /// Whether each line's content is ASCII only, where a UTF-8 column is a UTF-16 offset (2026-11-27-perf-pass, stage 4c: converting
    /// a column walked the line from its start on every call, a tenth of an analysis).
    private(set) var asciiLines: [Bool] = []

    init(_ string: String) {
        units = Array(string.utf16)
        let n = units.count
        var i = 0
        var ascii = true
        while i < n {
            let c = units[i]
            if c == 10 {
                lineContentEnds.append(i); i += 1
                lineEnds.append(i); lineStarts.append(i)
                asciiLines.append(ascii); ascii = true
            } else if c == 13 {
                lineContentEnds.append(i)
                i += (i + 1 < n && units[i + 1] == 10) ? 2 : 1
                lineEnds.append(i); lineStarts.append(i)
                asciiLines.append(ascii); ascii = true
            } else {
                if c >= 0x80 { ascii = false }
                i += 1
            }
        }
        lineContentEnds.append(n)
        lineEnds.append(n)
        asciiLines.append(ascii)
    }

    var lineCount: Int { lineStarts.count }
    var length: Int { units.count }

    /// Converts a 1-based (line, UTF-8 column) cmark position to a UTF-16 offset.
    func offset(line: Int, column: Int) -> Int {
        let li = min(max(line - 1, 0), lineCount - 1)
        let start = lineStarts[li], end = lineContentEnds[li]
        var bytes = column - 1
        if asciiLines[li] { return min(bytes <= 0 ? start : (bytes <= end - start ? start + bytes : lineEnds[li]), length) }
        var p = start
        while bytes > 0 && p < end {
            let u = units[p]
            if u < 0x80 { bytes -= 1; p += 1 }
            else if u < 0x800 { bytes -= 2; p += 1 }
            else if u >= 0xD800 && u < 0xDC00 { bytes -= 4; p += 2 }
            else { bytes -= 3; p += 1 }
        }
        if bytes > 0 { p = lineEnds[li] }   // pointed at/after the terminator
        return min(p, length)
    }

    /// The UTF-16 offset `bytes` UTF-8 bytes after `start` on its line (the line's end when it runs past the content, as `offset` does).
    func offset(from start: Int, utf8 bytes: Int) -> Int {
        let li = lineIndex(containing: start)
        var remaining = bytes
        if asciiLines[li], start >= lineStarts[li] {
            return min(remaining <= 0 ? start : (remaining <= lineContentEnds[li] - start ? start + remaining : lineEnds[li]), length)
        }
        var p = start
        while remaining > 0 && p < lineContentEnds[li] {
            let u = units[p]
            if u < 0x80 { remaining -= 1; p += 1 }
            else if u < 0x800 { remaining -= 2; p += 1 }
            else if u >= 0xD800 && u < 0xDC00 { remaining -= 4; p += 2 }
            else { remaining -= 3; p += 1 }
        }
        if remaining > 0 { p = lineEnds[li] }
        return min(p, length)
    }

    func lineIndex(containing offset: Int) -> Int {
        var lo = 0, hi = lineCount - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func string(_ r: NSRange) -> String {
        let a = max(0, r.location), b = min(length, NSMaxRange(r))
        guard b > a else { return "" }
        return String(decoding: units[a..<b], as: UTF16.self)
    }

    func isSpaceOrTab(_ i: Int) -> Bool { units[i] == 32 || units[i] == 9 }
}

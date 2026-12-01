import Foundation

/// UTF-16 line start offsets, matching NSString and LSP position encoding.
struct LineIndex {
    private(set) var starts: [Int] = [0]
    private(set) var length: Int = 0

    init() {}

    init(_ text: NSString) {
        rebuild(text)
    }

    mutating func rebuild(_ text: NSString) {
        let n = text.length
        length = n
        var result = [0]
        result.reserveCapacity(n / 30 + 1)
        guard n > 0 else { starts = result; return }
        var buffer = [UInt16](repeating: 0, count: n)
        text.getCharacters(&buffer, range: NSRange(location: 0, length: n))
        buffer.withUnsafeBufferPointer { c in
            var i = 0
            while i < n {
                let ch = c[i]
                if ch == 10 {
                    result.append(i + 1)
                } else if ch == 13 {
                    if i + 1 < n, c[i + 1] == 10 { i += 1 }
                    result.append(i + 1)
                }
                i += 1
            }
        }
        starts = result
    }

    var lineCount: Int { starts.count }

    /// 0-based line containing the UTF-16 offset.
    func line(at offset: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        let target = max(0, min(offset, length))
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= target { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func lineStart(_ line: Int) -> Int {
        starts[max(0, min(line, starts.count - 1))]
    }

    /// Range of the line's contents, excluding the line terminator.
    func contentRange(ofLine line: Int, in text: NSString) -> NSRange {
        let l = max(0, min(line, starts.count - 1))
        let s = starts[l]
        var e = l + 1 < starts.count ? starts[l + 1] : length
        while e > s {
            let ch = text.character(at: e - 1)
            if ch == 10 || ch == 13 { e -= 1 } else { break }
        }
        return NSRange(location: s, length: e - s)
    }

    /// Range of the line including its terminator.
    func fullRange(ofLine line: Int) -> NSRange {
        let l = max(0, min(line, starts.count - 1))
        let s = starts[l]
        let e = l + 1 < starts.count ? starts[l + 1] : length
        return NSRange(location: s, length: e - s)
    }

    func offset(line: Int, column: Int, in text: NSString) -> Int {
        let r = contentRange(ofLine: line, in: text)
        return r.location + max(0, min(column, r.length))
    }

    func position(of offset: Int) -> (line: Int, column: Int) {
        let l = line(at: offset)
        return (l, offset - starts[l])
    }
}

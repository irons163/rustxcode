import Foundation

/// Maps lines of an older version of a text to a newer one, so positions reported for the file
/// on disk can be shown in (or applied to) an editor with unsaved changes.
struct LineMap {
    private let exactLines: [Int?]
    private let newCount: Int

    init(old: String, new: String) {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        var map = [Int?](repeating: nil, count: a.count)
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] { map[start] = start; start += 1 }
        var endA = a.count, endB = b.count
        while endA > start, endB > start, a[endA - 1] == b[endB - 1] {
            endA -= 1; endB -= 1
            map[endA] = endB
        }
        // Only compare what's between the first and last change. If that's still very large,
        // leave those lines unmatched rather than stall the editor.
        if start < endA, start < endB, endA - start <= 2000, endB - start <= 2000 {
            let diff = Array(b[start..<endB]).difference(from: Array(a[start..<endA]))
            var removed = Set<Int>(), inserted = Set<Int>()
            for change in diff {
                switch change {
                case .remove(let offset, _, _): removed.insert(start + offset)
                case .insert(let offset, _, _): inserted.insert(start + offset)
                }
            }
            var j = start
            for i in start..<endA where !removed.contains(i) {
                while inserted.contains(j) { j += 1 }
                map[i] = j
                j += 1
            }
        }
        exactLines = map
        newCount = b.count
    }

    /// Where an unchanged line is now; nil if it was edited or deleted.
    func exact(_ line: Int) -> Int? { exactLines.indices.contains(line) ? exactLines[line] : nil }

    /// The best place to show something that was on `line`, even if the line itself changed.
    func nearest(_ line: Int) -> Int {
        if let line = exact(line) { return line }
        var previous = min(line, exactLines.count) - 1
        while previous >= 0, exactLines[previous] == nil { previous -= 1 }
        var next = line + 1
        while next < exactLines.count, exactLines[next] == nil { next += 1 }
        let base = previous >= 0 ? exactLines[previous]! + (line - previous) : line
        let limit = next < exactLines.count ? exactLines[next]! : newCount
        return max(0, min(base, limit - 1))
    }

    /// Moves an edit, but only if the lines it touches and their neighbors are unchanged.
    /// (The neighbors catch an insertion that was already made just before or after its line.)
    func move(_ edit: TextEdit) -> TextEdit? {
        guard edit.startLine >= 0, edit.startLine <= edit.endLine, let first = exact(edit.startLine) else { return nil }
        let delta = first - edit.startLine
        for line in max(0, edit.startLine - 1)...min(exactLines.count - 1, edit.endLine + 1) where exact(line) != line + delta { return nil }
        if edit.startLine == 0, first != 0 { return nil }
        guard edit.endLine < exactLines.count, edit.endLine + 1 < exactLines.count || edit.endLine + delta == newCount - 1 else { return nil }
        var moved = edit
        moved.startLine += delta
        moved.endLine += delta
        return moved
    }
}

import Foundation

/// Xcode "Open Quickly"-style fuzzy matcher: every query character must appear in order.
enum Fuzzy {
    struct Match {
        var score: Int
        var indices: [Int]   // UTF-16 offsets of matched characters in the candidate
    }

    static func match(_ query: String, in candidate: String) -> Match? {
        let q = Array(query.lowercased().utf16)
        if q.isEmpty { return Match(score: 0, indices: []) }
        let original = Array(candidate.utf16)
        let c = Array(candidate.lowercased().utf16)
        guard c.count == original.count else { return simpleMatch(query, candidate) }
        var qi = 0
        var indices: [Int] = []
        var score = 0
        var lastMatch = -2
        for (i, ch) in c.enumerated() where qi < q.count {
            if ch == q[qi] {
                var bonus = 1
                if i == 0 { bonus += 8 }
                else {
                    let prev = original[i - 1]
                    let isBoundary = prev == 0x5F || prev == 0x2F || prev == 0x2E || prev == 0x20 || prev == 0x3A || prev == 0x2D
                    let isCamel = (0x41...0x5A).contains(original[i]) && (0x61...0x7A).contains(prev)
                    if isBoundary || isCamel { bonus += 6 }
                }
                if lastMatch == i - 1 { bonus += 4 }
                score += bonus
                indices.append(i)
                lastMatch = i
                qi += 1
            }
        }
        guard qi == q.count else { return nil }
        if c.starts(with: q) { score += 20 }
        if c.count == q.count { score += 30 }
        score -= c.count / 8
        return Match(score: score, indices: indices)
    }

    private static func simpleMatch(_ query: String, _ candidate: String) -> Match? {
        candidate.localizedCaseInsensitiveContains(query) ? Match(score: 1, indices: []) : nil
    }
}

extension String {
    var nsString: NSString { self as NSString }

    func leadingWhitespace() -> String {
        String(prefix { $0 == " " || $0 == "\t" })
    }
}

extension URL {
    /// One stable identity per file: standardized path (/private/tmp → /tmp), no trailing slash.
    var canonical: URL {
        URL(filePath: standardizedFileURL.path(percentEncoded: false), directoryHint: .notDirectory)
    }

    var isDirectoryURL: Bool {
        (try? resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }

    func relativePath(from base: URL) -> String {
        let p = standardizedFileURL.path
        let b = base.canonical.path
        if p == b { return "" }
        if p.hasPrefix(b + "/") { return String(p.dropFirst(b.count + 1)) }
        return p
    }
}

extension Date {
    var xcodeTimestamp: String {
        let cal = Calendar.current
        let time = formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(self) { return "Today at \(time)" }
        if cal.isDateInYesterday(self) { return "Yesterday at \(time)" }
        return formatted(date: .abbreviated, time: .shortened)
    }
}

/// Simple main-actor debouncer.
@MainActor
final class Debouncer {
    private var work: DispatchWorkItem?
    let delay: TimeInterval
    init(delay: TimeInterval) { self.delay = delay }
    func schedule(_ block: @escaping @MainActor () -> Void) {
        work?.cancel()
        let item = DispatchWorkItem { MainActor.assumeIsolated { block() } }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
    func cancel() { work?.cancel(); work = nil }
}

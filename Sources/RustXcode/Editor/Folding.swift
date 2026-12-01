import Foundation

/// A foldable region: a multi-line `{ … }` block or `/* … */` comment.
struct FoldBlock: Equatable {
    enum Kind { case braces, comment }
    var kind: Kind
    /// Whole block including delimiters.
    var range: NSRange
    /// The part hidden when folded (between the delimiters).
    var foldRange: NSRange
    var startLine: Int
    var endLine: Int
    /// The block is a function or method body (for "Fold Methods & Functions").
    var isFunctionBody: Bool
}

enum FoldingAnalyzer {
    static func blocks(tokens: [Token], text: NSString, lineIndex: LineIndex) -> [FoldBlock] {
        var result: [FoldBlock] = []
        var stack: [Int] = []
        for t in tokens {
            switch t.kind {
            case .punctuation where t.length == 1:
                let ch = text.character(at: t.location)
                if ch == 123 { stack.append(t.location) }
                else if ch == 125, let open = stack.popLast() {
                    let startLine = lineIndex.line(at: open)
                    let endLine = lineIndex.line(at: t.location)
                    guard endLine > startLine else { continue }
                    let lineStart = lineIndex.lineStart(startLine)
                    let header = text.substring(with: NSRange(location: lineStart, length: open - lineStart))
                    let isFn = header.range(of: #"\bfn\s"#, options: .regularExpression) != nil
                    result.append(FoldBlock(kind: .braces, range: NSRange(location: open, length: t.location - open + 1),
                                            foldRange: NSRange(location: open + 1, length: t.location - open - 1),
                                            startLine: startLine, endLine: endLine, isFunctionBody: isFn))
                }
            case .comment, .docComment:
                let s = text.substring(with: NSRange(location: t.location, length: min(2, Int(t.length))))
                guard s == "/*", t.length >= 4 else { continue }
                let startLine = lineIndex.line(at: t.location)
                let endLine = lineIndex.line(at: t.end - 1)
                guard endLine > startLine else { continue }
                result.append(FoldBlock(kind: .comment, range: t.range,
                                        foldRange: NSRange(location: t.location + 2, length: Int(t.length) - 4),
                                        startLine: startLine, endLine: endLine, isFunctionBody: false))
            default:
                break
            }
        }
        return result.sorted { $0.range.location < $1.range.location }
    }

    /// Innermost block whose lines include `line`, preferring one that starts on that line.
    static func block(atLine line: Int, in blocks: [FoldBlock]) -> FoldBlock? {
        if let starting = blocks.filter({ $0.startLine == line }).min(by: { $0.range.length < $1.range.length }) {
            return starting
        }
        return blocks.filter { $0.startLine <= line && line <= $0.endLine }.min { $0.range.length < $1.range.length }
    }

    /// Innermost block containing a character offset.
    static func block(containing offset: Int, in blocks: [FoldBlock]) -> FoldBlock? {
        blocks.filter { $0.range.location < offset && offset <= NSMaxRange($0.range) }.min { $0.range.length < $1.range.length }
    }
}

import Foundation

struct FindMatch: Identifiable, Hashable {
    var id = UUID()
    var url: URL
    var line: Int
    var range: NSRange          // absolute range in the file
    var lineText: String
    var rangeInLine: NSRange
}

struct FindFileResult: Identifiable, Hashable {
    var id: URL { url }
    var url: URL
    var matches: [FindMatch]
}

/// Project-wide Find / Replace (Find navigator, ⇧⌘F).
@MainActor
@Observable
final class FindModel {
    enum Mode: String, CaseIterable, Identifiable { case find = "Find", replace = "Replace"; var id: String { rawValue } }
    enum Style: String, CaseIterable, Identifiable { case text = "Text", reference = "References", regex = "Regular Expression"; var id: String { rawValue } }
    enum Matching: String, CaseIterable, Identifiable {
        case containing = "Containing", matchingWord = "Matching Word", startingWith = "Starting With", endingWith = "Ending With"
        var id: String { rawValue }
    }

    var mode: Mode = .find
    var style: Style = .text
    var matching: Matching = .containing
    var ignoreCase = true
    var query = ""
    var replacement = ""
    var results: [FindFileResult] = []
    var isSearching = false
    var summary = ""
    var focusToken = 0
    @ObservationIgnored weak var workspace: Workspace?
    @ObservationIgnored private var task: Task<Void, Never>?

    static let textExtensions: Set<String> = ["rs", "toml", "md", "txt", "json", "yaml", "yml", "lock", "sh", "c", "h", "cpp", "hpp", "py", "js", "ts", "html", "css", "proto", "sql", "graphql", "wgsl", "glsl", "ron", ""]

    func regex() -> NSRegularExpression? {
        guard !query.isEmpty else { return nil }
        var pattern: String
        if style == .regex {
            pattern = query
        } else {
            pattern = NSRegularExpression.escapedPattern(for: query)
            switch matching {
            case .containing: break
            case .matchingWord: pattern = "\\b" + pattern + "\\b"
            case .startingWith: pattern = "\\b" + pattern
            case .endingWith: pattern = pattern + "\\b"
            }
        }
        if style == .reference { pattern = "\\b" + NSRegularExpression.escapedPattern(for: query) + "\\b" }
        return try? NSRegularExpression(pattern: pattern, options: ignoreCase && style != .reference ? [.caseInsensitive] : [])
    }

    func search() {
        task?.cancel()
        guard let ws = workspace, let tree = ws.fileTree, let re = regex() else {
            results = []
            summary = query.isEmpty ? "" : "Invalid pattern"
            return
        }
        let files = tree.allFiles().map(\.url).filter { Self.textExtensions.contains($0.pathExtension.lowercased()) }
        var buffers: [URL: String] = [:]
        for doc in ws.openDocuments { buffers[doc.url] = doc.text }
        isSearching = true
        let reference = style == .reference
        task = Task.detached(priority: .userInitiated) { [buffers] in
            var out: [FindFileResult] = []
            var total = 0
            for url in files {
                if Task.isCancelled { return }
                guard let text = buffers[url] ?? (try? String(contentsOf: url, encoding: .utf8))?.replacingOccurrences(of: "\r\n", with: "\n") else { continue }
                let ns = text as NSString
                let matches = Self.matches(re, in: ns, url: url, skippingCommentsAndStrings: reference)
                guard !matches.isEmpty else { continue }
                var list: [FindMatch] = []
                let lineIdx = LineIndex(ns)
                for m in matches.prefix(1000) {
                    let line = lineIdx.line(at: m.range.location)
                    let lineRange = lineIdx.contentRange(ofLine: line, in: ns)
                    let lineText = ns.substring(with: lineRange)
                    let trimmedLead = lineText.prefix { $0 == " " || $0 == "\t" }.utf16.count
                    let display = String(lineText.dropFirst(lineText.prefix { $0 == " " || $0 == "\t" }.count))
                    let inLine = NSRange(location: m.range.location - lineRange.location - trimmedLead, length: m.range.length)
                    list.append(FindMatch(url: url, line: line, range: m.range, lineText: display, rangeInLine: inLine))
                }
                guard !list.isEmpty else { continue }
                total += list.count
                out.append(FindFileResult(url: url, matches: list))
            }
            let summaryText = "\(total) result\(total == 1 ? "" : "s") in \(out.count) file\(out.count == 1 ? "" : "s")"
            let finalResults = out
            await MainActor.run { [weak self] in
                self?.results = finalResults
                self?.summary = summaryText
                self?.isSearching = false
            }
        }
    }

    nonisolated static func matches(_ re: NSRegularExpression, in text: NSString, url: URL,
                                    skippingCommentsAndStrings: Bool) -> [NSTextCheckingResult] {
        let found = re.matches(in: text as String, range: NSRange(location: 0, length: text.length))
        guard skippingCommentsAndStrings, !found.isEmpty else { return found }
        let skipped = Lexer.tokenize(text, language: SourceLanguage(url: url)).filter { $0.kind.isComment || $0.kind == .string }
        return found.filter { m in !skipped.contains { $0.location <= m.range.location && $0.end >= NSMaxRange(m.range) } }
    }

    func replaceAll() {
        guard let ws = workspace, let re = regex() else { return }
        for file in results {
            if let doc = ws.document(for: file.url) {
                let ns = doc.nsText
                // Search again: the file may have changed since the results were listed.
                let found = Self.matches(re, in: ns, url: file.url, skippingCommentsAndStrings: style == .reference)
                let edits = found.map { m -> TextEdit in
                    let replaced = style == .regex
                        ? re.replacementString(for: m, in: ns as String, offset: 0, template: replacement)
                        : replacement
                    let s = doc.lineIndex.position(of: m.range.location)
                    let e = doc.lineIndex.position(of: NSMaxRange(m.range))
                    return TextEdit(fileURL: file.url, startLine: s.line, startColumn: s.column, endLine: e.line, endColumn: e.column, newText: replaced)
                }
                ws.applyEdits(edits, to: file.url)
                if doc.isDirty { ws.save(doc) }
            }
        }
        search()
    }
}

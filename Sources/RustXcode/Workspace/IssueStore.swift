import Foundation

@MainActor
@Observable
final class IssueStore {
    private(set) var buildIssues: [Issue] = []
    private(set) var liveIssues: [URL: [Issue]] = [:]
    private(set) var testIssues: [Issue] = []
    private(set) var sortedIssues: [Issue] = []
    private(set) var errorCount = 0
    private(set) var warningCount = 0
    @ObservationIgnored var onChange: (() -> Void)?
    private var byFile: [URL: [Issue]] = [:]

    func issues(for url: URL) -> [Issue] { byFile[url] ?? [] }

    func clearBuild() { buildIssues = []; recompute() }

    func appendBuild(_ issue: Issue) {
        if buildIssues.contains(where: { $0.locationKey == issue.locationKey && $0.severity == issue.severity }) { return }
        buildIssues.append(issue)
        recompute()
    }

    func setLive(_ issues: [Issue], for url: URL) {
        if issues.isEmpty { liveIssues.removeValue(forKey: url) } else { liveIssues[url] = issues }
        recompute()
    }

    func clearLive() { liveIssues = [:]; recompute() }

    func setTestIssues(_ issues: [Issue]) { testIssues = issues; recompute() }

    func shiftLines(in url: URL, afterLine line: Int, delta: Int) {
        func shift(_ list: inout [Issue]) -> Bool {
            var changed = false
            for i in list.indices {
                for f in list[i].fixIts.indices {
                    for e in list[i].fixIts[f].edits.indices where list[i].fixIts[f].edits[e].fileURL == url && list[i].fixIts[f].edits[e].startLine > line {
                        list[i].fixIts[f].edits[e].startLine += delta
                        list[i].fixIts[f].edits[e].endLine += delta
                        changed = true
                    }
                }
                guard list[i].fileURL == url, list[i].line > line else { continue }
                list[i].line = max(line, list[i].line + delta)
                list[i].endLine = max(list[i].line, list[i].endLine + delta)
                changed = true
            }
            return changed
        }
        var b = buildIssues, t = testIssues
        var live = liveIssues[url] ?? []
        let c1 = shift(&b), c2 = shift(&t), c3 = shift(&live)
        guard c1 || c2 || c3 else { return }
        buildIssues = b
        testIssues = t
        if !live.isEmpty { liveIssues[url] = live }
        recompute()
    }

    func moveLines(in url: URL, using map: LineMap) {
        func move(_ issue: Issue) -> Issue {
            var issue = issue
            // A fix is only kept if all of its code is still there.
            issue.fixIts = issue.fixIts.compactMap { fix in
                var fix = fix
                for i in fix.edits.indices where fix.edits[i].fileURL == url {
                    guard let edit = map.move(fix.edits[i]) else { return nil }
                    fix.edits[i] = edit
                }
                return fix
            }
            if issue.fileURL == url {
                let length = issue.endLine - issue.line
                issue.line = map.nearest(issue.line)
                issue.endLine = issue.line + length
            }
            return issue
        }
        buildIssues = buildIssues.map(move)
        testIssues = testIssues.map(move)
        if let live = liveIssues[url] { liveIssues[url] = live.map(move) }
        recompute()
    }

    /// A fixed issue stays listed until the next build, but can't be fixed again.
    func removeFixIts(ofIssueWith fix: FixIt) {
        for i in buildIssues.indices where buildIssues[i].fixIts.contains(where: { $0.id == fix.id }) { buildIssues[i].fixIts = [] }
        recompute()
    }

    private func recompute() {
        var seen = Set<String>()
        var merged: [Issue] = []
        for issue in buildIssues + testIssues where seen.insert(issue.locationKey).inserted { merged.append(issue) }
        if AppSettings.shared.showLiveIssues {
            for (_, list) in liveIssues {
                for issue in list where seen.insert(issue.locationKey).inserted { merged.append(issue) }
            }
        }
        merged.sort { a, b in
            let pa = a.fileURL?.path ?? "", pb = b.fileURL?.path ?? ""
            if pa != pb { return pa < pb }
            if a.line != b.line { return a.line < b.line }
            return a.severity > b.severity
        }
        sortedIssues = merged
        errorCount = merged.filter { $0.severity == .error }.count
        warningCount = merged.filter { $0.severity == .warning }.count
        byFile = Dictionary(grouping: merged.filter { $0.fileURL != nil }, by: { $0.fileURL! })
        onChange?()
    }

    var groupedByFile: [(url: URL?, issues: [Issue])] {
        var order: [URL?] = []
        var map: [URL?: [Issue]] = [:]
        for issue in sortedIssues {
            if map[issue.fileURL] == nil { order.append(issue.fileURL) }
            map[issue.fileURL, default: []].append(issue)
        }
        return order.map { ($0, map[$0] ?? []) }
    }
}

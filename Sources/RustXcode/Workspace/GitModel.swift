import AppKit
import Foundation
import SwiftUI

enum GitFileStatus: String {
    case modified = "M", added = "A", deleted = "D", untracked = "?", renamed = "R", conflicted = "U", typeChanged = "T"

    var color: Color {
        switch self {
        case .conflicted: return .xcodeError
        case .deleted: return .xcodeError
        default: return .secondary
        }
    }
}

struct GitChange: Identifiable, Hashable {
    var id: URL { url }
    var url: URL
    var status: GitFileStatus
    var staged: Bool
    /// Where a renamed file came from; committed together with the new path.
    var original: URL?
}

struct BlameLine: Hashable {
    var sha: String
    var author: String
    var date: Date?
    var summary: String
    var isUncommitted: Bool { sha.allSatisfy { $0 == "0" } }
}

struct GitCommit: Identifiable, Hashable {
    var id: String { hash }
    var hash: String
    var author: String
    var date: Date
    var message: String
    var shortHash: String { String(hash.prefix(7)) }
}

@MainActor
@Observable
final class GitModel {
    var isRepository = false
    var branch: String?
    var upstream: String?
    var ahead = 0
    var behind = 0
    var statuses: [URL: GitFileStatus] = [:]
    var changes: [GitChange] = []
    var branches: [String] = []
    var remoteBranches: [String] = []
    var tags: [String] = []
    var recentCommits: [GitCommit] = []
    var lineChanges: [URL: [Int: LineChange]] = [:]
    var isBusy = false
    var lastMessage: String?
    @ObservationIgnored weak var workspace: Workspace?
    @ObservationIgnored private let debouncer = Debouncer(delay: 0.6)
    @ObservationIgnored private let lineChangesDebouncer = Debouncer(delay: 0.4)
    @ObservationIgnored private var lineChangesRequest = 0
    @ObservationIgnored private var repoRoot: URL?

    private var git: String? { ShellEnvironment.which("git") }
    private var root: URL { workspace?.rootURL ?? URL(fileURLWithPath: "/") }

    func scheduleRefresh() {
        debouncer.schedule { [weak self] in self?.refresh() }
    }

    /// Updates the change bars once typing pauses.
    func scheduleLineChanges() {
        guard isRepository else { return }
        lineChangesDebouncer.schedule { [weak self] in Task { await self?.refreshLineChanges() } }
    }

    func refresh() {
        guard let git else { return }
        let root = self.root
        Task {
            let top = await ProcessRunner.capture(git, ["rev-parse", "--show-toplevel"], in: root)
            guard top.status == 0 else {
                isRepository = false
                branch = nil
                statuses = [:]
                changes = []
                return
            }
            isRepository = true
            let repo = URL(fileURLWithPath: top.stdout.trimmingCharacters(in: .whitespacesAndNewlines)).canonical
            repoRoot = repo
            let status = await ProcessRunner.capture(git, ["status", "--porcelain=v1", "-z", "-b", "--untracked-files=all"], in: root)
            parseStatus(status.stdout, repo: repo)
            let refs = await ProcessRunner.capture(git, ["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes", "refs/tags"], in: root)
            var heads: [String] = [], remotes: [String] = [], tagList: [String] = []
            for line in refs.stdout.split(separator: "\n") {
                let s = String(line)
                if s.hasPrefix("refs/heads/") { heads.append(String(s.dropFirst(11))) }
                else if s.hasPrefix("refs/remotes/"), !s.hasSuffix("/HEAD") { remotes.append(String(s.dropFirst(13))) }
                else if s.hasPrefix("refs/tags/") { tagList.append(String(s.dropFirst(10))) }
            }
            branches = heads
            remoteBranches = remotes
            tags = tagList
            recentCommits = await log(arguments: ["-n", "40"])
            await refreshLineChanges()
        }
    }

    private func parseStatus(_ output: String, repo: URL) {
        var newStatuses: [URL: GitFileStatus] = [:]
        var newChanges: [GitChange] = []
        let entries = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var i = 0
        while i < entries.count {
            let entry = entries[i]
            if entry.hasPrefix("## ") {
                parseBranchLine(String(entry.dropFirst(3)))
                i += 1
                continue
            }
            guard entry.count >= 4 else { i += 1; continue }
            let x = entry[entry.startIndex]
            let y = entry[entry.index(after: entry.startIndex)]
            let path = String(entry.dropFirst(3))
            var original: URL?
            if x == "R" || x == "C" {          // the next entry is the original path
                i += 1
                if x == "R", i < entries.count { original = repo.appendingPathComponent(entries[i]).canonical }
            }
            let url = repo.appendingPathComponent(path).canonical
            let code: Character = (x == "?" ) ? "?" : (y != " " ? y : x)
            let status: GitFileStatus
            if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") { status = .conflicted }
            else { status = GitFileStatus(rawValue: String(code)) ?? .modified }
            newStatuses[url] = status
            newChanges.append(GitChange(url: url, status: status, staged: x != " " && x != "?", original: original))
            i += 1
        }
        if newStatuses != statuses { statuses = newStatuses }
        changes = newChanges.sorted { $0.url.path < $1.url.path }
    }

    private func parseBranchLine(_ line: String) {
        // e.g. "main...origin/main [ahead 1, behind 2]" or "No commits yet on main"
        var l = line
        ahead = 0; behind = 0; upstream = nil
        if l.hasPrefix("No commits yet on ") { branch = String(l.dropFirst(18)); return }
        if let bracket = l.range(of: " [") {
            let info = l[bracket.upperBound...].dropLast()
            for part in info.split(separator: ",") {
                let p = part.trimmingCharacters(in: .whitespaces)
                if p.hasPrefix("ahead ") { ahead = Int(p.dropFirst(6)) ?? 0 }
                if p.hasPrefix("behind ") { behind = Int(p.dropFirst(7)) ?? 0 }
            }
            l = String(l[..<bracket.lowerBound])
        }
        if let dots = l.range(of: "...") {
            branch = String(l[..<dots.lowerBound])
            upstream = String(l[dots.upperBound...])
        } else {
            branch = l == "HEAD (no branch)" ? "HEAD" : l
        }
    }

    func log(arguments: [String], path: URL? = nil) async -> [GitCommit] {
        guard let git else { return [] }
        var args = ["log", "--pretty=format:%H%x1f%an%x1f%at%x1f%s%x1e"] + arguments
        if let path { args += ["--follow", "--", path.path] }
        let r = await ProcessRunner.capture(git, args, in: root)
        guard r.status == 0 else { return [] }
        return r.stdout.split(separator: "\u{1e}").compactMap { rec in
            let f = rec.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 4 else { return nil }
            return GitCommit(hash: f[0], author: f[1], date: Date(timeIntervalSince1970: TimeInterval(f[2]) ?? 0), message: f[3])
        }
    }

    func refreshLineChanges() async {
        guard let git, isRepository, let ws = workspace else { return }
        lineChangesRequest += 1
        let request = lineChangesRequest
        var result: [URL: [Int: LineChange]] = [:]
        for doc in ws.openDocuments where doc.loadError == nil {
            if doc.isDirty {
                // Git only knows the file on disk; compare what's in the editor.
                guard statuses[doc.url] != .untracked, let head = await headContent(doc.url) else { continue }
                let version = doc.version
                let changes = await diff(old: head.replacingOccurrences(of: "\r\n", with: "\n"), new: doc.text)
                guard request == lineChangesRequest else { return }
                guard doc.version == version else { scheduleLineChanges(); return }
                result[doc.url] = Self.parseHunks(changes)
                continue
            }
            guard let status = statuses[doc.url], status != .untracked else { continue }
            let r = await ProcessRunner.capture(git, ["diff", "-U0", "--no-color", "--no-ext-diff", "HEAD", "--", doc.url.path], in: root)
            result[doc.url] = Self.parseHunks(r.stdout)
        }
        guard request == lineChangesRequest else { return }     // a newer request is running
        lineChanges = result
        ws.refreshAllDecorations()
    }

    nonisolated static func parseHunks(_ diff: String) -> [Int: LineChange] {
        var result: [Int: LineChange] = [:]
        let re = try! NSRegularExpression(pattern: #"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@"#, options: [.anchorsMatchLines])
        let ns = diff as NSString
        for m in re.matches(in: diff, range: NSRange(location: 0, length: ns.length)) {
            func num(_ i: Int, _ def: Int) -> Int { m.range(at: i).location == NSNotFound ? def : Int(ns.substring(with: m.range(at: i))) ?? def }
            let oldCount = num(2, 1)
            let newStart = num(3, 1)
            let newCount = num(4, 1)
            if newCount == 0 {
                result[max(0, newStart - 1)] = .deleted
            } else {
                for l in newStart..<(newStart + newCount) { result[l - 1] = oldCount == 0 ? .added : .modified }
            }
        }
        return result
    }

    // MARK: Authors (blame) and comparison

    /// `git blame --porcelain` for a file, one entry per line (Editor > Authors).
    func blame(_ url: URL) async -> [BlameLine] {
        guard let git, isRepository else { return [] }
        let r = await ProcessRunner.capture(git, ["blame", "--porcelain", "--", url.path], in: root, timeout: 60)
        guard r.status == 0 else { return [] }
        return Self.parseBlame(r.stdout)
    }

    nonisolated static func parseBlame(_ output: String) -> [BlameLine] {
        struct Info { var author = ""; var time: TimeInterval = 0; var summary = "" }
        var infos: [String: Info] = [:]
        var result: [BlameLine] = []
        var currentSHA: String?
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("\t") {
                if let sha = currentSHA {
                    let info = infos[sha] ?? Info()
                    let uncommitted = sha.allSatisfy { $0 == "0" }
                    result.append(BlameLine(sha: sha, author: uncommitted ? "Not Committed Yet" : info.author,
                                            date: uncommitted ? nil : Date(timeIntervalSince1970: info.time),
                                            summary: uncommitted ? "Local changes" : info.summary))
                }
                continue
            }
            let parts = line.split(separator: " ", maxSplits: 1)
            guard let first = parts.first else { continue }
            if first.count == 40, first.allSatisfy(\.isHexDigit) {
                currentSHA = String(first)
                if infos[currentSHA!] == nil { infos[currentSHA!] = Info() }
                continue
            }
            guard let sha = currentSHA, parts.count == 2 else { continue }
            let value = String(parts[1])
            switch first {
            case "author": infos[sha]?.author = value
            case "author-time": infos[sha]?.time = TimeInterval(value) ?? 0
            case "summary": infos[sha]?.summary = value
            default: break
            }
        }
        return result
    }

    /// The file's content at HEAD (nil if untracked).
    func headContent(_ url: URL) async -> String? {
        guard let git, let repo = repoRoot ?? Optional(root) else { return nil }
        let rel = url.relativePath(from: repo)
        let r = await ProcessRunner.capture(git, ["show", "HEAD:\(rel)"], in: root, timeout: 30)
        return r.status == 0 ? r.stdout : nil
    }

    /// Lines removed from `old` and added to `new` (0-based), via `git diff --no-index`.
    func diffLines(old: String, new: String) async -> (removed: Set<Int>, added: Set<Int>) {
        Self.parseRemovedAdded(await diff(old: old, new: new))
    }

    private func diff(old: String, new: String) async -> String {
        guard let git else { return "" }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-diff-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a"), b = dir.appendingPathComponent("b")
        try? old.write(to: a, atomically: true, encoding: .utf8)
        try? new.write(to: b, atomically: true, encoding: .utf8)
        let r = await ProcessRunner.capture(git, ["diff", "--no-index", "-U0", "--no-color", "--no-ext-diff", a.path, b.path], in: dir)
        return r.stdout
    }

    nonisolated static func parseRemovedAdded(_ diff: String) -> (removed: Set<Int>, added: Set<Int>) {
        var removed = Set<Int>(), added = Set<Int>()
        let re = try! NSRegularExpression(pattern: #"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@"#, options: [.anchorsMatchLines])
        let ns = diff as NSString
        for m in re.matches(in: diff, range: NSRange(location: 0, length: ns.length)) {
            func num(_ i: Int, _ def: Int) -> Int { m.range(at: i).location == NSNotFound ? def : Int(ns.substring(with: m.range(at: i))) ?? def }
            let oldStart = num(1, 1), oldCount = num(2, 1), newStart = num(3, 1), newCount = num(4, 1)
            if oldCount > 0 { for l in oldStart..<(oldStart + oldCount) { removed.insert(l - 1) } }
            if newCount > 0 { for l in newStart..<(newStart + newCount) { added.insert(l - 1) } }
        }
        return (removed, added)
    }

    // MARK: Operations

    @discardableResult
    func run(_ args: [String]) async -> (Bool, String) {
        guard let git else { return (false, "git not found") }
        isBusy = true
        let r = await ProcessRunner.capture(git, args, in: root, timeout: 120)
        isBusy = false
        let output = (r.stdout + r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        lastMessage = output
        refresh()
        return (r.status == 0, output)
    }

    /// Runs an operation started from a menu: saves first when it uses or changes working files,
    /// and shows git's message if it fails.
    private func perform(_ args: [String], saving: Bool = false) async {
        if saving, workspace?.saveAll() == false { return }
        let (ok, output) = await run(args)
        if !ok { report("“git \(args[0])” failed.", output) }
        workspace?.reloadOpenDocuments()
    }

    private func report(_ title: String, _ detail: String) {
        workspace?.presentError(NSError(domain: "RustXcode.git", code: 1, userInfo: [
            NSLocalizedDescriptionKey: title,
            NSLocalizedRecoverySuggestionErrorKey: String(detail.prefix(1500)),
        ]))
    }

    func commit(message: String, files: [URL]) async -> (Bool, String) {
        guard !files.isEmpty else { return (false, "No files selected") }
        guard workspace?.saveAll() != false else { return (false, "Some files couldn’t be saved.") }
        let originals = changes.filter { files.contains($0.url) }.compactMap(\.original)
        let paths = (files + originals).map(\.path)
        // The old name of a staged rename is no longer known to `git add`, so only add what exists there.
        let (ok, out) = await run(["add", "-A", "--"] + files.map(\.path))
        guard ok else { return (false, out) }
        return await run(["commit", "-m", message, "--"] + paths)
    }

    /// Asks first: changes to tracked files can't be recovered. New files go to the Trash.
    func confirmDiscard(_ urls: [URL]) {
        let urls = urls.filter { statuses[$0] != nil }
        guard !urls.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = urls.count == 1 ? "Discard all changes in “\(urls[0].lastPathComponent)”?"
                                            : "Discard all changes in \(urls.count) files?"
        alert.informativeText = "Changes to tracked files can’t be undone. New files are moved to the Trash."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        let act: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            Task { for url in urls { await self?.discard(url) } }
        }
        if let window = workspace?.window {
            alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { act(response) } }
        } else {
            act(alert.runModal())
        }
    }

    /// Discards without asking; see `confirmDiscard`.
    func discard(_ url: URL) async {
        let isNew = statuses[url] == .untracked || statuses[url] == .added
        if isNew {
            // Not in HEAD, so there's nothing to restore: keep a copy in the Trash.
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch {
                workspace?.presentError(error)
                return
            }
            if statuses[url] == .added { await run(["rm", "--cached", "--quiet", "--", url.path]) }
            workspace?.forgetItems([url])
            refresh()
        } else {
            let (ok, output) = await run(["checkout", "HEAD", "--", url.path])
            guard ok else { report("Couldn’t discard changes in “\(url.lastPathComponent)”.", output); return }
            // The editor's unsaved edits were discarded too; don't let them be saved back.
            if let doc = workspace?.documents[url] {
                do { try doc.revertToDisk() } catch { workspace?.presentError(error) }
            }
        }
    }

    func initRepository() async { await perform(["init"]) }
    func fetch() async { await perform(["fetch", "--all", "--prune"]) }
    func pull() async { await perform(["pull", "--ff-only"], saving: true) }
    func push() async {
        if upstream == nil, let branch { await perform(["push", "-u", "origin", branch]) }
        else { await perform(["push"]) }
    }
    func checkout(_ branch: String) async { await perform(["checkout", branch, "--"], saving: true) }
    func createBranch(_ name: String) async { await perform(["checkout", "-b", name], saving: true) }

    func fileStatusBadge(_ url: URL) -> GitFileStatus? { statuses[url.canonical] }
}

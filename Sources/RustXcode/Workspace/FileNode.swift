import Foundation
import CoreServices

/// Value-type file tree for the Project navigator.
struct FileNode: Identifiable, Hashable {
    let url: URL
    let name: String
    let isDirectory: Bool
    var children: [FileNode]?

    var id: URL { url }

    static func == (a: FileNode, b: FileNode) -> Bool { a.url == b.url && a.children == b.children }
    func hash(into h: inout Hasher) { h.combine(url) }

    static let ignoredNames: Set<String> = [".git", ".DS_Store", ".hg", ".svn", ".idea", ".vscode", "node_modules"]

    static func scan(_ url: URL, root: URL, hideTarget: Bool, budget: inout Int) -> FileNode {
        let url = url.canonical
        let isDir = url.isDirectoryURL
        guard isDir else { return FileNode(url: url, name: url.lastPathComponent, isDirectory: false, children: nil) }
        var children: [FileNode] = []
        if budget > 0, let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: []) {
            for item in items {
                let name = item.lastPathComponent
                if ignoredNames.contains(name) { continue }
                if hideTarget && name == "target" && url == root.canonical { continue }
                budget -= 1
                if budget <= 0 { break }
                children.append(scan(item, root: root, hideTarget: hideTarget, budget: &budget))
            }
        }
        children.sort { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return FileNode(url: url, name: url.lastPathComponent, isDirectory: true, children: children)
    }

    func find(_ target: URL) -> FileNode? {
        if url == target { return self }
        for c in children ?? [] { if let f = c.find(target) { return f } }
        return nil
    }

    /// All files (not directories) in depth-first order.
    func allFiles() -> [FileNode] {
        if !isDirectory { return [self] }
        return (children ?? []).flatMap { $0.allFiles() }
    }

    /// Filter the tree by name, keeping ancestors of matches.
    func filtered(_ query: String) -> FileNode? {
        if query.isEmpty { return self }
        if !isDirectory { return name.localizedCaseInsensitiveContains(query) ? self : nil }
        let kids = (children ?? []).compactMap { $0.filtered(query) }
        if kids.isEmpty && !name.localizedCaseInsensitiveContains(query) { return nil }
        return FileNode(url: url, name: name, isDirectory: true, children: kids)
    }

    func filtered(keeping urls: Set<URL>) -> FileNode? {
        if !isDirectory { return urls.contains(url) ? self : nil }
        let kids = (children ?? []).compactMap { $0.filtered(keeping: urls) }
        if kids.isEmpty { return nil }
        return FileNode(url: url, name: name, isDirectory: true, children: kids)
    }
}

/// FSEvents wrapper delivering coalesced change notifications on the main queue.
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let handler: ([String]) -> Void

    init(url: URL, handler: @escaping ([String]) -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = unsafeBitCast(paths, to: NSArray.self)
            let list = (0..<count).compactMap { array[$0] as? String }
            watcher.handler(list)
        }
        stream = FSEventStreamCreate(nil, callback, &context, [url.path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}

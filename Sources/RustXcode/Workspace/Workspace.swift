import AppKit
import SwiftUI

enum NavigatorKind: Int, CaseIterable, Identifiable {
    case project, sourceControl, symbol, find, issue, test, debug, breakpoint, report
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .project: return "Project"
        case .sourceControl: return "Source Control"
        case .symbol: return "Symbols"
        case .find: return "Find"
        case .issue: return "Issues"
        case .test: return "Tests"
        case .debug: return "Debug"
        case .breakpoint: return "Breakpoints"
        case .report: return "Reports"
        }
    }

    var symbol: String {
        switch self {
        case .project: return "folder"
        case .sourceControl: return "square.on.square.badge.person.crop"
        case .symbol: return "list.bullet.indent"
        case .find: return "magnifyingglass"
        case .issue: return "exclamationmark.triangle"
        case .test: return "checkmark.diamond"
        case .debug: return "gauge.with.dots.needle.33percent"
        case .breakpoint: return "arrowshape.right"
        case .report: return "text.bubble"
        }
    }
}

enum InspectorKind: Int, CaseIterable, Identifiable {
    case file, history, quickHelp
    var id: Int { rawValue }
    var title: String { ["File", "History", "Quick Help"][rawValue] }
    var symbol: String { ["doc", "clock", "questionmark.circle"][rawValue] }
}

struct EditorTab: Identifiable, Hashable {
    enum Content: Hashable {
        case file(URL)
        case project
        case report(UUID)
        case comparison(URL)
    }
    var id = UUID()
    var content: Content
    var isPreview: Bool
}

extension EditorTab.Content {
    /// The document this tab edits, if any.
    var documentURL: URL? {
        switch self {
        case .file(let url), .comparison(let url): return url
        case .project, .report: return nil
        }
    }
}

/// One editor in the editor area. Xcode-style split editors are a row (or column) of panes,
/// each with its own tabs.
struct EditorPane: Identifiable, Equatable {
    var id = UUID()
    var tabs: [EditorTab] = []
    var activeTabID: UUID?
    var activeTab: EditorTab? { tabs.first { $0.id == activeTabID } }
}

enum SplitAxis: String, Codable {
    case horizontal   // editors side by side ("Add Editor on Right")
    case vertical     // editors stacked ("Add Editor Below")
}

struct BreakpointAction: Identifiable, Codable, Hashable {
    enum Kind: String, Codable, CaseIterable { case log = "Log Message", debuggerCommand = "Debugger Command" }
    var id = UUID()
    var kind: Kind
    var text: String
}

/// A source breakpoint with Xcode's options: condition, ignore count, actions, auto-continue.
struct Breakpoint: Identifiable, Codable, Hashable {
    var id = UUID()
    var fileURL: URL
    var line: Int          // 0-based
    var isEnabled = true
    var condition = ""
    var ignoreCount = 0
    var actions: [BreakpointAction] = []
    var autoContinue = false

    init(fileURL: URL, line: Int, isEnabled: Bool = true, condition: String = "") {
        self.fileURL = fileURL
        self.line = line
        self.isEnabled = isEnabled
        self.condition = condition
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        fileURL = try c.decode(URL.self, forKey: .fileURL)
        line = try c.decode(Int.self, forKey: .line)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        condition = try c.decodeIfPresent(String.self, forKey: .condition) ?? ""
        ignoreCount = try c.decodeIfPresent(Int.self, forKey: .ignoreCount) ?? 0
        actions = try c.decodeIfPresent([BreakpointAction].self, forKey: .actions) ?? []
        autoContinue = try c.decodeIfPresent(Bool.self, forKey: .autoContinue) ?? false
    }

    var hasOptions: Bool { !condition.isEmpty || ignoreCount > 0 || !actions.isEmpty || autoContinue }

    /// Pure logpoint: only log actions and auto-continue, which lldb-dap evaluates itself.
    var isLogpoint: Bool { autoContinue && !actions.isEmpty && actions.allSatisfy { $0.kind == .log } }
}

struct HistoryEntry: Equatable {
    var url: URL
    var offset: Int
}

struct QuickHelpState: Equatable {
    var symbol: String
    var markdown: String
}

@MainActor
@Observable
final class Workspace: Identifiable {
    let id = UUID()
    let rootURL: URL
    var name: String

    // Navigator
    var fileTree: FileNode?
    var expandedFolders: Set<URL> = []
    var navigatorSelection: URL?
    var navigatorFilter = ""
    var navigator: NavigatorKind = .project
    var columnVisibility: NavigationSplitViewVisibility = .all

    // Editor
    var panes: [EditorPane] = []
    var activePaneID = UUID()
    var splitAxis: SplitAxis = .horizontal
    var paneWeights: [CGFloat] = [1]
    var documents: [URL: EditorDocument] = [:]
    var showOpenQuickly = false
    var showGoToLine = false
    var showDocumentItems = false
    var showLibrary = false

    // Inspector / debug area
    var showInspector = true
    var inspector: InspectorKind = .file
    var showDebugArea = false
    var debugAreaHeight: CGFloat = 230
    var quickHelp: QuickHelpState?

    // Project
    var metadata: CargoMetadata?
    var metadataError: String?
    var schemes: [Scheme] = []
    var activeSchemeID: String? { didSet { persistSchemes() } }
    var destinations: [Destination] = [.host]
    var destination: Destination = .host
    var showSchemeEditor = false
    var showNewFileSheet = false
    var newFileFolder: URL?
    var showCommitSheet = false

    // Breakpoints
    var breakpoints: [Breakpoint] = [] { didSet { persistBreakpoints(); refreshAllDecorations() } }
    var breakpointsActive = true { didSet { refreshAllDecorations(); debugger.syncBreakpoints() } }

    let issues = IssueStore()
    let console = ConsoleModel()
    let build = BuildController()
    let lsp: LanguageService
    let tests = TestStore()
    let git = GitModel()
    let find = FindModel()
    let debugger = DebuggerModel()
    let monitor = ProcessMonitor()
    let findBar = FindBarModel()

    /// Line coverage from the last test run with code coverage enabled.
    var coverage: [URL: FileCoverage] = [:]
    @ObservationIgnored var symbolIndex: [URL: [OutlineSymbol]] = [:]
    var symbolIndexVersion = 0
    @ObservationIgnored private var history: [HistoryEntry] = []
    @ObservationIgnored private var historyIndex = -1
    /// Asks what to do when a document can't be saved. Replaced in tests.
    @ObservationIgnored lazy var resolveSaveFailure: (EditorDocument, Error) -> SaveFailureChoice = { SaveFailureChoice.ask($0, $1) }
    @ObservationIgnored private var closeGuard: WindowCloseGuard?
    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private let treeDebouncer = Debouncer(delay: 0.3)
    @ObservationIgnored private let quickHelpDebouncer = Debouncer(delay: 0.45)
    @ObservationIgnored private var popover: NSPopover?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var settingsObserver: NSObjectProtocol?
    @ObservationIgnored private var focusObserver: NSObjectProtocol?

    init(root: URL) {
        rootURL = root.canonical
        name = root.lastPathComponent
        lsp = LanguageService(root: root.canonical)
        panes = [EditorPane(id: activePaneID)]
        lsp.workspace = self
        build.workspace = self
        tests.workspace = self
        git.workspace = self
        find.workspace = self
        debugger.workspace = self
        findBar.workspace = self
        issues.onChange = { [weak self] in self?.refreshAllDecorations() }
        breakpoints = ProjectStateStore.load([Breakpoint].self, root: rootURL, name: "breakpoints") ?? []
        if let saved = ProjectStateStore.load([Scheme].self, root: rootURL, name: "schemes") { schemes = saved }
        activeSchemeID = UserDefaults.standard.string(forKey: "project.activeScheme.\(rootURL.path)")
    }

    func start() {
        reloadTree()
        expandedFolders.insert(rootURL)
        expandedFolders.insert(rootURL.appendingPathComponent("src").canonical)
        loadMetadata()
        lsp.start()
        debugger.loadWatches()
        git.refresh()
        loadDestinations()
        watcher = DirectoryWatcher(url: rootURL) { [weak self] paths in
            MainActor.assumeIsolated { self?.filesChanged(paths) }
        }
        focusObserver = NotificationCenter.default.addObserver(forName: CodeTextView.didBecomeActive, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.editorViewBecameActive(note.object as? CodeTextView) }
        }
        settingsObserver = NotificationCenter.default.addObserver(forName: AppSettings.editorSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.documents.values.forEach { $0.applySettings() }
                self?.refreshAllDecorations()
                if AppSettings.shared.showAuthors { self?.documents.values.forEach { doc in if doc.blame.isEmpty { self?.refreshBlame(doc) } } }
            }
        }
        RecentProjects.shared.add(rootURL)
        // Restore the previous editor tabs and layout, like Xcode; otherwise open main.rs.
        restoreLayout()
        if tabs.isEmpty {
            for candidate in ["src/main.rs", "src/lib.rs", "Cargo.toml"] {
                let url = rootURL.appendingPathComponent(candidate)
                if FileManager.default.fileExists(atPath: url.path) {
                    openFile(url, permanent: true)
                    navigatorSelection = url.canonical
                    break
                }
            }
        }
    }

    func close() {
        saveLayout()
        build.stopAll()
        debugger.stop()
        lsp.stop()
        watcher?.stop()
        watcher = nil
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
    }

    /// Saves everything before the window or app closes. Returns false if the user cancelled.
    func prepareToClose() -> Bool { saveAll() }

    /// Lets unsaved changes that can't be written keep the window open.
    func guardClosing(of window: NSWindow) {
        guard closeGuard?.window !== window || window.delegate !== closeGuard else { return }
        closeGuard = WindowCloseGuard(window: window) { [weak self] in self?.prepareToClose() ?? true }
    }

    private struct SavedLayout: Codable {
        var files: [String]
        var active: String?
        var expanded: [String]
        var showInspector: Bool
        var showDebugArea: Bool
        var debugAreaHeight: Double
        var navigator: Int
        var inspector: Int
        var panes: [[String]]?
        var paneActive: [String]?
        var axis: SplitAxis?
    }

    func saveLayout() {
        let files = tabs.compactMap { tab -> String? in
            if case .file(let url) = tab.content { return url.path }
            return nil
        }
        let active = activeDocument?.url.path
        let paneFiles = panes.map { pane in
            pane.tabs.compactMap { tab -> String? in
                if case .file(let url) = tab.content { return url.path }
                return nil
            }
        }
        let paneActive = panes.map { pane -> String in
            if let tab = pane.activeTab, case .file(let url) = tab.content { return url.path }
            return ""
        }
        let layout = SavedLayout(files: files, active: active, expanded: expandedFolders.map(\.path),
                                 showInspector: showInspector, showDebugArea: showDebugArea,
                                 debugAreaHeight: Double(debugAreaHeight), navigator: navigator.rawValue, inspector: inspector.rawValue,
                                 panes: paneFiles, paneActive: paneActive, axis: splitAxis)
        ProjectStateStore.save(layout, root: rootURL, name: "layout")
    }

    func restoreLayout() {
        guard let layout = ProjectStateStore.load(SavedLayout.self, root: rootURL, name: "layout") else { return }
        showInspector = layout.showInspector
        showDebugArea = layout.showDebugArea
        debugAreaHeight = CGFloat(layout.debugAreaHeight)
        navigator = NavigatorKind(rawValue: layout.navigator) ?? .project
        inspector = InspectorKind(rawValue: layout.inspector) ?? .file
        expandedFolders.formUnion(layout.expanded.map { URL(filePath: $0, directoryHint: .notDirectory) })
        if let paneFiles = layout.panes, paneFiles.count > 1 {
            splitAxis = layout.axis ?? .horizontal
            for (i, files) in paneFiles.enumerated() {
                if i > 0 {
                    let pane = EditorPane()
                    panes.append(pane)
                    activePaneID = pane.id
                }
                for path in files where FileManager.default.fileExists(atPath: path) {
                    openFile(URL(fileURLWithPath: path), permanent: true, recordHistory: false)
                }
                if let active = layout.paneActive?[safe: i], !active.isEmpty, FileManager.default.fileExists(atPath: active) {
                    openFile(URL(fileURLWithPath: active), permanent: true, recordHistory: false)
                }
            }
            paneWeights = Array(repeating: 1, count: panes.count)
            activePaneID = panes[0].id
            return
        }
        for path in layout.files where FileManager.default.fileExists(atPath: path) {
            openFile(URL(fileURLWithPath: path), permanent: true, recordHistory: false)
        }
        if let active = layout.active, FileManager.default.fileExists(atPath: active) {
            let url = URL(fileURLWithPath: active).canonical
            openFile(url, permanent: true, recordHistory: false)
            navigatorSelection = url
        }
    }

    var hasCargoManifest: Bool { FileManager.default.fileExists(atPath: rootURL.appendingPathComponent("Cargo.toml").path) }

    // MARK: Files

    func reloadTree() {
        let root = rootURL
        let hide = AppSettings.shared.hideTargetFolder
        Task.detached(priority: .userInitiated) {
            var budget = 25_000
            let tree = FileNode.scan(root, root: root, hideTarget: hide, budget: &budget)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.fileTree != tree { self.fileTree = tree }
                self.indexRustFiles(tree)
            }
        }
    }

    private func indexRustFiles(_ tree: FileNode) {
        let files = tree.allFiles().filter { $0.url.pathExtension == "rs" }.map(\.url)
        let open = Set(documents.keys)
        Task.detached(priority: .utility) {
            var index: [URL: [OutlineSymbol]] = [:]
            for url in files where !open.contains(url) {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let ns = text as NSString
                let tokens = Lexer.tokenize(ns, language: .rust)
                index[url] = RustOutline.parse(tokens: tokens, text: ns)
            }
            await MainActor.run { [weak self, index] in
                guard let self else { return }
                let existing = Set(files)
                self.symbolIndex = self.symbolIndex.filter { existing.contains($0.key) }
                for (k, v) in index where self.documents[k] == nil { self.symbolIndex[k] = v }
                for (url, doc) in self.documents where doc.language == .rust { self.symbolIndex[url] = doc.symbols }
                self.symbolIndexVersion += 1
                self.tests.rebuild()
            }
        }
    }

    private func filesChanged(_ paths: [String]) {
        var treeChanged = false
        var gitChanged = false
        var changedURLs: [URL] = []
        let targetPrefix = rootURL.appendingPathComponent("target").path + "/"
        for p in paths {
            if p.contains("/.git/") || p.hasSuffix("/.git") { gitChanged = true; continue }
            if p.hasPrefix(targetPrefix) { continue }
            treeChanged = true
            gitChanged = true
            changedURLs.append(URL(fileURLWithPath: p).canonical)
        }
        if treeChanged {
            treeDebouncer.schedule { [weak self] in
                guard let self else { return }
                self.reloadTree()
                for url in changedURLs {
                    self.documents[url]?.reloadIfChangedOnDisk()
                    if url.lastPathComponent == "Cargo.toml" { self.loadMetadata() }
                }
                self.lsp.didChangeWatchedFiles(changedURLs.filter { !self.documents.keys.contains($0) })
            }
        }
        if gitChanged { git.scheduleRefresh() }
    }

    // MARK: Cargo metadata & schemes

    func loadMetadata() {
        guard hasCargoManifest, let cargo = AppSettings.shared.resolvedCargo else {
            metadataError = hasCargoManifest ? "cargo not found" : nil
            if !hasCargoManifest { schemes = [] }
            return
        }
        let root = rootURL
        Task {
            let result = await ProcessRunner.capture(cargo, ["metadata", "--format-version", "1", "--no-deps"], in: root)
            guard result.status == 0, let data = result.stdout.data(using: .utf8) else {
                metadataError = ANSIRenderer.stripped(result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
                return
            }
            do {
                let meta = try JSONDecoder().decode(CargoMetadata.self, from: data)
                metadata = meta
                metadataError = nil
                updateSchemes(from: meta)
            } catch {
                metadataError = error.localizedDescription
            }
        }
    }

    private func updateSchemes(from meta: CargoMetadata) {
        var result: [Scheme] = []
        for pkg in meta.members {
            let bins = pkg.targets.filter(\.isBin)
            for t in bins {
                let existing = schemes.first { $0.package == pkg.name && $0.target == t.name && $0.kind == .bin }
                result.append(existing ?? Scheme(package: pkg.name, target: t.name, kind: .bin))
            }
            if bins.isEmpty, pkg.targets.contains(where: \.isLib) {
                let existing = schemes.first { $0.package == pkg.name && $0.kind == .library }
                result.append(existing ?? Scheme(package: pkg.name, target: pkg.name, kind: .library))
            }
            for t in pkg.targets where t.isExample {
                let existing = schemes.first { $0.package == pkg.name && $0.target == t.name && $0.kind == .example }
                result.append(existing ?? Scheme(package: pkg.name, target: t.name, kind: .example))
            }
        }
        schemes = result
        if activeScheme == nil { activeSchemeID = result.first?.id }
        persistSchemes()
    }

    var activeScheme: Scheme? { schemes.first { $0.id == activeSchemeID } }

    func updateActiveScheme(_ transform: (inout Scheme) -> Void) {
        guard let idx = schemes.firstIndex(where: { $0.id == activeSchemeID }) else { return }
        transform(&schemes[idx])
        persistSchemes()
    }

    private func persistSchemes() {
        ProjectStateStore.save(schemes, root: rootURL, name: "schemes")
        UserDefaults.standard.set(activeSchemeID, forKey: "project.activeScheme.\(rootURL.path)")
    }

    private func loadDestinations() {
        guard let rustup = ShellEnvironment.which("rustup") else { return }
        let root = rootURL
        Task {
            let result = await ProcessRunner.capture(rustup, ["target", "list", "--installed"], in: root)
            let host = await ProcessRunner.capture(ShellEnvironment.which("rustc") ?? "rustc", ["-vV"], in: root)
            let hostTriple = host.stdout.components(separatedBy: "\n").first { $0.hasPrefix("host:") }?
                .replacingOccurrences(of: "host:", with: "").trimmingCharacters(in: .whitespaces)
            let triples = result.stdout.split(separator: "\n").map(String.init).filter { $0 != hostTriple && !$0.isEmpty }
            destinations = [.host] + triples.map { Destination(triple: $0) }
        }
    }

    // MARK: Tabs & documents

    var openDocuments: [EditorDocument] { Array(documents.values) }

    private var activePaneIndex: Int { panes.firstIndex { $0.id == activePaneID } ?? 0 }

    /// Tabs of the focused editor pane.
    var tabs: [EditorTab] {
        get { panes.isEmpty ? [] : panes[activePaneIndex].tabs }
        set { if !panes.isEmpty { panes[activePaneIndex].tabs = newValue } }
    }

    /// Selected tab of the focused editor pane.
    var activeTabID: UUID? {
        get { panes.isEmpty ? nil : panes[activePaneIndex].activeTabID }
        set { if !panes.isEmpty { panes[activePaneIndex].activeTabID = newValue } }
    }

    var activeTab: EditorTab? { tabs.first { $0.id == activeTabID } }

    func pane(_ id: UUID) -> EditorPane? { panes.first { $0.id == id } }

    func activateTab(_ tabID: UUID, in paneID: UUID) {
        activePaneID = paneID
        activeTabID = tabID
        focusActiveEditor()
    }

    /// Identifies the focused editor view: Code Review has its own view of the document.
    private var activeEditorKey: UUID {
        if let tab = activeTab, case .comparison = tab.content { return tab.id }
        return activePaneID
    }

    func focusActiveEditor() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let doc = self.activeDocument else { return }
            doc.activate(pane: self.activeEditorKey)
            if let tv = doc.textView { tv.window?.makeFirstResponder(tv) }
        }
    }

    /// Track which editor pane has keyboard focus (clicking into an editor focuses it).
    private func editorViewBecameActive(_ tv: CodeTextView?) {
        guard let tv, let container = tv.editorContainer,
              let pane = panes.first(where: { $0.id == container.paneID || $0.tabs.contains { $0.id == container.paneID } }),
              documents.values.contains(where: { $0.allTextViews.contains(tv) }) else { return }
        if activePaneID != pane.id { activePaneID = pane.id }
        for doc in documents.values where doc.allTextViews.contains(tv) { doc.activate(pane: container.paneID) }
    }

    // MARK: Split editors

    /// "Add Editor on Right" (⌃⌘T) / "Add Editor Below" (⌃⌥⌘T): opens the current file in a new editor.
    func addEditor(axis: SplitAxis, after paneID: UUID? = nil) {
        let sourceIndex = paneID.flatMap { id in panes.firstIndex { $0.id == id } } ?? activePaneIndex
        let source = panes[sourceIndex]
        if panes.count == 1 { splitAxis = axis }
        var pane = EditorPane()
        var sourceSelection: NSRange?
        var sourceScroll: NSPoint?
        if let tab = source.activeTab {
            let copy = EditorTab(content: tab.content, isPreview: false)
            pane.tabs = [copy]
            pane.activeTabID = copy.id
            if case .file(let url) = tab.content, let doc = documents[url] {
                let view = doc.makeEditorView(pane: source.id)
                sourceSelection = view.textView.selectedRange()
                sourceScroll = view.scrollView.contentView.bounds.origin
            }
        }
        panes.insert(pane, at: sourceIndex + 1)
        paneWeights = Array(repeating: 1, count: panes.count)
        activePaneID = pane.id
        if let tab = pane.activeTab, case .file(let url) = tab.content, let doc = documents[url] {
            let view = doc.makeEditorView(pane: pane.id)
            doc.activate(pane: pane.id)
            DispatchQueue.main.async {
                if let sel = sourceSelection, NSMaxRange(sel) <= doc.storage.length { view.textView.setSelectedRange(sel) }
                if let origin = sourceScroll {
                    view.scrollView.contentView.scroll(to: origin)
                    view.scrollView.reflectScrolledClipView(view.scrollView.contentView)
                }
                view.window?.makeFirstResponder(view.textView)
            }
        }
    }

    /// "Close Editor" (⌃⇧⌘W).
    func closeEditor(_ paneID: UUID? = nil) {
        guard panes.count > 1 else { return }
        let idx = paneID.flatMap { id in panes.firstIndex { $0.id == id } } ?? activePaneIndex
        guard saveBeforeClosing(panes[idx].tabs) else { return }
        let pane = panes.remove(at: idx)
        paneWeights = Array(repeating: 1, count: panes.count)
        if activePaneID == pane.id { activePaneID = panes[min(idx, panes.count - 1)].id }
        for tab in pane.tabs { releaseDocumentIfUnused(tab, paneID: pane.id) }
        focusActiveEditor()
    }

    func focusNextEditor() {
        guard panes.count > 1 else { return }
        activePaneID = panes[(activePaneIndex + 1) % panes.count].id
        focusActiveEditor()
    }

    var activeDocument: EditorDocument? {
        guard let url = activeTab?.content.documentURL else { return nil }
        return documents[url]
    }

    func document(for url: URL) -> EditorDocument? {
        let u = url.canonical
        if let d = documents[u] { return d }
        guard FileManager.default.fileExists(atPath: u.path), !u.isDirectoryURL else { return nil }
        let doc = EditorDocument(url: u, workspace: self)
        documents[u] = doc
        lsp.didOpen(doc)
        if doc.language == .rust { symbolIndex[u] = doc.symbols }
        if AppSettings.shared.showAuthors { refreshBlame(doc) }
        return doc
    }

    /// Open a file in the editor. Single-click navigator selection uses `permanent: false`
    /// to get Xcode's italic preview tab.
    @discardableResult
    func openFile(_ url: URL, permanent: Bool = false, selecting range: NSRange? = nil, line: Int? = nil, column: Int = 0,
                  focus: Bool = false, recordHistory: Bool = true) -> EditorDocument? {
        let u = url.canonical
        guard let doc = document(for: u) else { return nil }
        if recordHistory { recordCurrentLocation() }
        if let idx = tabs.firstIndex(where: { $0.content == .file(u) }) {
            if permanent { tabs[idx].isPreview = false }
            activeTabID = tabs[idx].id
        } else if !permanent, let previewIdx = tabs.firstIndex(where: \.isPreview) {
            let old = tabs[previewIdx]
            tabs[previewIdx] = EditorTab(content: .file(u), isPreview: true)
            activeTabID = tabs[previewIdx].id
            releaseDocumentIfUnused(old, paneID: activePaneID)
        } else {
            let tab = EditorTab(content: .file(u), isPreview: !permanent)
            if let activeIdx = tabs.firstIndex(where: { $0.id == activeTabID }) {
                tabs.insert(tab, at: activeIdx + 1)
            } else {
                tabs.append(tab)
            }
            activeTabID = tab.id
        }
        _ = doc.makeEditorView(pane: activePaneID)
        doc.activate(pane: activePaneID)
        if range != nil || line != nil {
            DispatchQueue.main.async { [weak doc] in
                guard let doc, let tv = doc.textView else { return }
                if let range, NSMaxRange(range) <= doc.storage.length {
                    tv.setSelectedRange(range)
                    tv.scrollToCenter(range)
                } else if let line {
                    tv.goToLine(line, column: column)
                }
                if recordHistory { self.recordCurrentLocation() }
            }
        }
        if focus {
            DispatchQueue.main.async { [weak doc] in
                guard let tv = doc?.textView else { return }
                tv.window?.makeFirstResponder(tv)
            }
        }
        return doc
    }

    func openProjectEditor() {
        if let idx = tabs.firstIndex(where: { $0.content == .project }) {
            activeTabID = tabs[idx].id
        } else if let previewIdx = tabs.firstIndex(where: \.isPreview) {
            let old = tabs[previewIdx]
            tabs[previewIdx] = EditorTab(content: .project, isPreview: true)
            activeTabID = tabs[previewIdx].id
            releaseDocumentIfUnused(old, paneID: activePaneID)
        } else {
            let tab = EditorTab(content: .project, isPreview: true)
            tabs.append(tab)
            activeTabID = tab.id
        }
    }

    func openReport(_ id: UUID) {
        if let idx = tabs.firstIndex(where: { $0.content == .report(id) }) {
            activeTabID = tabs[idx].id
        } else if let previewIdx = tabs.firstIndex(where: \.isPreview) {
            let old = tabs[previewIdx]
            tabs[previewIdx] = EditorTab(content: .report(id), isPreview: true)
            activeTabID = tabs[previewIdx].id
            releaseDocumentIfUnused(old, paneID: activePaneID)
        } else {
            let tab = EditorTab(content: .report(id), isPreview: true)
            tabs.append(tab)
            activeTabID = tab.id
        }
    }

    func makeTabPermanent(_ id: UUID) {
        for p in panes.indices {
            if let idx = panes[p].tabs.firstIndex(where: { $0.id == id }) { panes[p].tabs[idx].isPreview = false }
        }
    }

    func closeTab(_ id: UUID) {
        guard let p = panes.firstIndex(where: { $0.tabs.contains { $0.id == id } }),
              let idx = panes[p].tabs.firstIndex(where: { $0.id == id }) else { return }
        let paneID = panes[p].id
        guard saveBeforeClosing([panes[p].tabs[idx]]) else { return }
        let tab = panes[p].tabs.remove(at: idx)
        if panes[p].activeTabID == id {
            let remaining = panes[p].tabs
            panes[p].activeTabID = remaining.isEmpty ? nil : remaining[min(idx, remaining.count - 1)].id
        }
        releaseDocumentIfUnused(tab, paneID: paneID)
        // Closing the last tab of a split editor closes that editor, like Xcode.
        if panes[p].tabs.isEmpty && panes.count > 1 { closeEditor(paneID) }
    }

    func closeOtherTabs(_ id: UUID) {
        guard let pane = panes.first(where: { $0.tabs.contains { $0.id == id } }) else { return }
        for tab in pane.tabs where tab.id != id { closeTab(tab.id) }
    }

    @discardableResult
    func closeActiveTab() -> Bool {
        if let id = activeTabID {
            closeTab(id)
            return true
        }
        if panes.count > 1 {
            closeEditor()
            return true
        }
        return false
    }

    /// Drop the pane's editor view for a closed tab, and the document once no pane shows it.
    private func releaseDocumentIfUnused(_ tab: EditorTab, paneID: UUID) {
        guard let url = tab.content.documentURL, let doc = documents[url] else { return }
        let paneStillShows = pane(paneID)?.tabs.contains { $0.content == .file(url) } ?? false
        if !paneStillShows { doc.removeEditorView(pane: paneID) }
        doc.removeEditorView(pane: tab.id)      // Code Review's editor, if this was one
        releaseIfHidden(doc)
    }

    /// Picks up files changed by an operation such as checkout without waiting for file events.
    func reloadOpenDocuments() {
        for doc in documents.values { doc.reloadIfChangedOnDisk() }
    }

    private func isShown(_ url: URL) -> Bool {
        panes.contains { $0.tabs.contains { $0.content.documentURL == url } }
    }

    /// Saves and drops a document no tab shows. If it can't be saved it stays open, so nothing is lost.
    private func releaseIfHidden(_ doc: EditorDocument) {
        guard !isShown(doc.url), !doc.isDirty || save(doc) else { return }
        lsp.didClose(doc)
        documents.removeValue(forKey: doc.url)
    }

    /// Saves documents that only the given tabs show. Returns false if the user cancelled.
    private func saveBeforeClosing(_ closing: [EditorTab]) -> Bool {
        let ids = Set(closing.map(\.id))
        let stillShown = Set(panes.flatMap(\.tabs).filter { !ids.contains($0.id) }.compactMap(\.content.documentURL))
        for url in Set(closing.compactMap(\.content.documentURL)).subtracting(stillShown) {
            if let doc = documents[url], doc.isDirty, !save(doc) { return false }
        }
        return true
    }

    func selectTab(offset: Int) {
        guard !tabs.isEmpty, let idx = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        let newIdx = (idx + offset + tabs.count) % tabs.count
        activeTabID = tabs[newIdx].id
    }

    func saveActive() {
        guard let doc = activeDocument else { return }
        save(doc)
    }

    /// Saves one document, asking what to do if it can't be written. Returns false if it's still unsaved.
    @discardableResult
    func save(_ doc: EditorDocument) -> Bool {
        var overwriting = false
        while true {
            do {
                try doc.save(overwriting: overwriting)
                return true
            } catch {
                switch resolveSaveFailure(doc, error) {
                case .overwrite:
                    if overwriting { return false }
                    overwriting = true
                case .discard:
                    doc.isDirty = false
                    if FileManager.default.fileExists(atPath: doc.url.path) { try? doc.revertToDisk() }
                    return true
                case .cancel:
                    return false
                }
            }
        }
    }

    /// Returns false as soon as the user cancels saving a document.
    @discardableResult
    func saveAll() -> Bool {
        for doc in Array(documents.values) where doc.isDirty {
            if !save(doc) { return false }
        }
        return true
    }

    func presentError(_ error: Error) {
        let alert = NSAlert(error: error)
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    // MARK: History (Navigate > Go Back / Go Forward)

    private func recordCurrentLocation() {
        guard let doc = activeDocument else { return }
        let entry = HistoryEntry(url: doc.url, offset: doc.textView?.selectedRange().location ?? 0)
        if historyIndex >= 0, historyIndex < history.count, history[historyIndex].url == entry.url,
           abs(history[historyIndex].offset - entry.offset) < 2 { return }
        if historyIndex < history.count - 1 { history.removeSubrange((historyIndex + 1)...) }
        history.append(entry)
        if history.count > 100 { history.removeFirst() }
        historyIndex = history.count - 1
    }

    var canGoBack: Bool { historyIndex > 0 }
    var canGoForward: Bool { historyIndex < history.count - 1 }

    func goBack() {
        recordCurrentLocation()
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        let e = history[historyIndex]
        openFile(e.url, permanent: true, selecting: NSRange(location: e.offset, length: 0), recordHistory: false)
    }

    func goForward() {
        guard historyIndex < history.count - 1 else { return }
        historyIndex += 1
        let e = history[historyIndex]
        openFile(e.url, permanent: true, selecting: NSRange(location: e.offset, length: 0), recordHistory: false)
    }

    // MARK: Navigator

    func revealInNavigator(_ url: URL) {
        let u = url.canonical
        var parent = u.deletingLastPathComponent()
        while parent.path.hasPrefix(rootURL.path) {
            expandedFolders.insert(parent.canonical)
            if parent.canonical == rootURL { break }
            parent = parent.deletingLastPathComponent()
        }
        navigatorSelection = u
        navigator = .project
        if columnVisibility == .detailOnly { columnVisibility = .all }
    }

    func showNavigator(_ kind: NavigatorKind) {
        navigator = kind
        if columnVisibility == .detailOnly { columnVisibility = .all }
    }

    func toggleNavigator() {
        withAnimation { columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly }
    }

    func toggleInspector() { withAnimation { showInspector.toggle() } }

    func toggleDebugArea() { withAnimation(.easeInOut(duration: 0.2)) { showDebugArea.toggle() } }

    // MARK: Document callbacks

    func documentDidChange(_ doc: EditorDocument) {
        for p in panes.indices {
            if let idx = panes[p].tabs.firstIndex(where: { $0.content == .file(doc.url) }), panes[p].tabs[idx].isPreview {
                panes[p].tabs[idx].isPreview = false
            }
        }
        lsp.didChange(doc)
        git.scheduleLineChanges()
        if findBar.isVisible, findBar.document === doc { findBar.update() }
    }

    /// ⌘F / ⌥⌘F: the in-editor find bar of the focused editor.
    func showFindBar(replace: Bool) {
        guard let tab = activeTab, case .file = tab.content else { NSSound.beep(); return }
        findBar.show(in: activePaneID, replace: replace)
    }

    func refreshBlame(_ doc: EditorDocument) {
        Task { doc.blame = await git.blame(doc.url) }
    }

    /// View > Show Code Review: the file's HEAD version beside the local changes.
    func openComparison(_ url: URL? = nil) {
        guard let target = url ?? activeDocument?.url else { NSSound.beep(); return }
        _ = document(for: target)       // the right side edits the real document
        let content = EditorTab.Content.comparison(target.canonical)
        if let idx = tabs.firstIndex(where: { $0.content == content }) {
            activeTabID = tabs[idx].id
        } else {
            let tab = EditorTab(content: content, isPreview: false)
            if let activeIdx = tabs.firstIndex(where: { $0.id == activeTabID }) { tabs.insert(tab, at: activeIdx + 1) } else { tabs.append(tab) }
            activeTabID = tab.id
        }
    }

    func documentDidSave(_ doc: EditorDocument) {
        lsp.didSave(doc)
        if AppSettings.shared.showAuthors { refreshBlame(doc) }
        git.scheduleRefresh()
    }

    func documentContentReplaced(_ doc: EditorDocument) {
        lsp.didChange(doc)
        git.scheduleLineChanges()
    }

    func documentSymbolsChanged(_ doc: EditorDocument) {
        guard doc.language == .rust else { return }
        symbolIndex[doc.url] = doc.symbols
        symbolIndexVersion += 1
        tests.rebuild()
        doc.gutter?.tests = tests.gutterStatuses(for: doc)
    }

    func cursorMoved(in doc: EditorDocument) {
        guard showInspector, inspector == .quickHelp, doc.language == .rust else { return }
        quickHelpDebouncer.schedule { [weak self, weak doc] in
            guard let self, let doc, let tv = doc.textView else { return }
            let offset = tv.selectedRange().location
            guard let r = tv.identifierRange(at: offset) else { return }
            let symbol = doc.nsText.substring(with: r)
            Task {
                if let md = await self.lsp.hover(doc, offset: r.location) {
                    self.quickHelp = QuickHelpState(symbol: symbol, markdown: md)
                }
            }
        }
    }

    func refreshAllDecorations() {
        for doc in documents.values { doc.refreshDecorations() }
    }

    // MARK: Breakpoints

    func breakpointLines(for url: URL) -> [Int: Bool] {
        var result: [Int: Bool] = [:]
        for bp in breakpoints where bp.fileURL == url { result[bp.line] = bp.isEnabled }
        return result
    }

    func toggleBreakpoint(url: URL, line: Int) {
        if let idx = breakpoints.firstIndex(where: { $0.fileURL == url && $0.line == line }) {
            breakpoints.remove(at: idx)
        } else {
            breakpoints.append(Breakpoint(fileURL: url, line: line))
            breakpointsActive = true
        }
        debugger.syncBreakpoints()
    }

    func updateBreakpoint(_ id: UUID, _ change: (inout Breakpoint) -> Void) {
        guard let idx = breakpoints.firstIndex(where: { $0.id == id }) else { return }
        change(&breakpoints[idx])
        debugger.syncBreakpoints()
    }

    func breakpoint(url: URL, line: Int) -> Breakpoint? {
        breakpoints.first { $0.fileURL == url && $0.line == line }
    }

    func setBreakpoint(url: URL, line: Int, enabled: Bool) {
        if let idx = breakpoints.firstIndex(where: { $0.fileURL == url && $0.line == line }) {
            breakpoints[idx].isEnabled = enabled
            debugger.syncBreakpoints()
        }
    }

    func removeBreakpoint(url: URL, line: Int) {
        breakpoints.removeAll { $0.fileURL == url && $0.line == line }
        debugger.syncBreakpoints()
    }

    func addBreakpointAtCurrentLine() {
        guard let doc = activeDocument else { return }
        toggleBreakpoint(url: doc.url, line: doc.cursorLine)
    }

    func shiftLineMarkers(in url: URL, afterLine line: Int, removed: Int, added: Int) {
        let delta = added - removed
        guard delta != 0 else { return }
        var changed = false
        var bps = breakpoints
        for i in bps.indices where bps[i].fileURL == url && bps[i].line > line {
            bps[i].line = max(line, bps[i].line + delta)
            changed = true
        }
        if changed {
            // Merge duplicates created by deleting lines.
            var seen = Set<String>()
            bps = bps.filter { seen.insert("\($0.fileURL.path)#\($0.line)").inserted }
            breakpoints = bps
        }
        issues.shiftLines(in: url, afterLine: line, delta: delta)
    }

    /// Like `shiftLineMarkers`, for when a file's whole text is replaced.
    func moveLineMarkers(in url: URL, using map: LineMap) {
        var moved = breakpoints
        for i in moved.indices where moved[i].fileURL == url { moved[i].line = map.nearest(moved[i].line) }
        if moved.map(\.line) != breakpoints.map(\.line) {
            var seen = Set<String>()
            breakpoints = moved.filter { seen.insert("\($0.fileURL.path)#\($0.line)").inserted }
        }
        issues.moveLines(in: url, using: map)
    }

    private func persistBreakpoints() {
        ProjectStateStore.save(breakpoints, root: rootURL, name: "breakpoints")
    }

    // MARK: Annotations

    func annotations(for url: URL) -> [LineAnnotation] {
        var byLine: [Int: LineAnnotation] = [:]
        for issue in issues.issues(for: url) where issue.severity >= .warning {
            let sev: LineAnnotation.Severity = issue.severity == .error ? .error : .warning
            if var existing = byLine[issue.line] {
                existing.count += 1
                if sev > existing.severity { existing.severity = sev; existing.message = issue.message; existing.issueID = issue.id }
                byLine[issue.line] = existing
            } else {
                byLine[issue.line] = LineAnnotation(line: issue.line, severity: sev, message: issue.message, issueID: issue.id)
            }
        }
        return Array(byLine.values)
    }

    func jumpToIssue(_ issue: Issue) {
        guard let url = issue.fileURL else { return }
        guard let doc = openFile(url, permanent: true, focus: true) else { return }
        DispatchQueue.main.async {
            let offset = doc.offset(line: issue.line, column: issue.column)
            doc.textView?.setSelectedRange(NSRange(location: offset, length: 0))
            doc.textView?.scrollToCenter(NSRange(location: offset, length: 0))
        }
    }

    func jumpToNextIssue(forward: Bool) {
        let all = issues.sortedIssues.filter { $0.fileURL != nil && $0.severity >= .warning }
        guard !all.isEmpty else { return }
        let currentURL = activeDocument?.url
        let currentLine = activeDocument?.cursorLine ?? -1
        let paths = all.map { ($0.fileURL!.path, $0.line) }
        func less(_ a: (String, Int), _ b: (String, Int)) -> Bool { a.0 == b.0 ? a.1 < b.1 : a.0 < b.0 }
        let current = (currentURL?.path ?? "", currentLine)
        let target: Issue
        if forward {
            target = zip(all, paths).first { less(current, $0.1) }?.0 ?? all[0]
        } else {
            target = zip(all, paths).reversed().first { less($0.1, current) }?.0 ?? all[all.count - 1]
        }
        jumpToIssue(target)
    }

    // MARK: Popovers in the editor

    func showPopover<Content: View>(_ content: Content, relativeTo rect: NSRect, of view: NSView, edge: NSRectEdge = .maxY) {
        popover?.close()
        let p = NSPopover()
        p.behavior = .transient
        p.animates = true
        p.contentViewController = NSHostingController(rootView: content.environment(self))
        p.show(relativeTo: rect, of: view, preferredEdge: edge)
        popover = p
    }

    func closePopover() { popover?.close(); popover = nil }

    func rect(for range: NSRange, in tv: CodeTextView) -> NSRect {
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return .zero }
        let g = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var r = lm.boundingRect(forGlyphRange: g, in: tc)
        r.origin.x += tv.textContainerOrigin.x
        r.origin.y += tv.textContainerOrigin.y
        return r
    }

    func showQuickHelpPopover(in doc: EditorDocument, at offset: Int) {
        guard let tv = doc.textView, let r = tv.identifierRange(at: offset) else { return }
        let rect = rect(for: r, in: tv)
        let symbol = doc.nsText.substring(with: r)
        Task {
            let md = await lsp.hover(doc, offset: r.location)
            let content = QuickHelpPopoverView(symbol: symbol, markdown: md ?? "No Quick Help available for “\(symbol)”.")
            showPopover(content, relativeTo: rect, of: tv)
            if let md { quickHelp = QuickHelpState(symbol: symbol, markdown: md) }
        }
    }

    func showIssuePopover(for annotation: LineAnnotation, in doc: EditorDocument, rect: NSRect) {
        guard let tv = doc.textView else { return }
        let lineIssues = issues.issues(for: doc.url).filter { $0.line == annotation.line }
        let content = IssuePopoverView(issues: lineIssues, document: doc)
        showPopover(content, relativeTo: rect, of: tv, edge: .minY)
    }

    func jumpToDefinition(in doc: EditorDocument, at offset: Int) {
        guard let tv = doc.textView, let r = tv.identifierRange(at: offset) else { return }
        let symbol = doc.nsText.substring(with: r)
        Task {
            let locations = await lsp.definition(doc, offset: r.location)
            if let loc = locations.first {
                if let target = self.openFile(loc.url, permanent: true, focus: true) {
                    DispatchQueue.main.async {
                        let range = target.range(lsp: loc.range)
                        target.textView?.setSelectedRange(range)
                        target.textView?.scrollToCenter(range)
                        target.textView?.showFindIndicator(for: range)
                        self.recordCurrentLocation()
                    }
                }
                return
            }
            // Fallback: lexical symbol index.
            for (url, symbols) in symbolIndex {
                if let s = symbols.flatMap({ $0.flattened() }).first(where: { $0.name == symbol && $0.kind != .mark }) {
                    openFile(url, permanent: true, selecting: s.nameRange, focus: true)
                    return
                }
            }
            NSSound.beep()
        }
    }

    func beginRename(in doc: EditorDocument, at offset: Int) {
        guard let tv = doc.textView else { return }
        Task {
            guard let (range, placeholder) = await lsp.prepareRename(doc, offset: offset) else { NSSound.beep(); return }
            let rect = rect(for: range, in: tv)
            let view = RenamePopoverView(original: placeholder) { [weak self, weak doc] newName in
                guard let self, let doc else { return }
                self.closePopover()
                Task {
                    if let edit = await self.lsp.rename(doc, offset: range.location, newName: newName) {
                        self.applyWorkspaceEdit(edit, service: self.lsp)
                    }
                }
            }
            showPopover(view, relativeTo: rect, of: tv)
        }
    }

    /// Edit All in Scope (⌃⌘E): a cursor in every occurrence of the symbol under the caret.
    func editAllInScope() {
        guard let doc = activeDocument, let tv = doc.textView else { return }
        let caret = tv.selectedRange().location
        Task {
            var ranges = await lsp.documentHighlights(doc, offset: caret)
            if ranges.count < 2 { ranges = tv.textualOccurrencesInScope() }
            guard ranges.count > 1 else { NSSound.beep(); return }
            tv.beginEditAll(occurrences: ranges)
        }
    }

    func formatActiveDocument() {
        guard let doc = activeDocument else { return }
        Task {
            if let edits = await lsp.formatting(doc), !edits.isEmpty {
                let sel = doc.textView?.selectedRange()
                doc.apply(edits)
                if let sel, NSMaxRange(sel) <= doc.storage.length { doc.textView?.setSelectedRange(sel) }
            } else if doc.language == .rust, let rustfmt = ShellEnvironment.which("rustfmt") {
                // Fallback to rustfmt over stdin.
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".rs")
                try? doc.text.write(to: tmp, atomically: true, encoding: .utf8)
                let r = await ProcessRunner.capture(rustfmt, ["--edition", "2021", tmp.path], in: rootURL)
                if r.status == 0, let formatted = try? String(contentsOf: tmp, encoding: .utf8), formatted != doc.text {
                    let lines = doc.lineIndex.lineCount
                    doc.apply([TextEdit(fileURL: doc.url, startLine: 0, startColumn: 0, endLine: lines, endColumn: 0, newText: formatted)])
                }
                try? FileManager.default.removeItem(at: tmp)
            }
        }
    }

    func applyWorkspaceEdit(_ edit: JSON, service: LanguageService) {
        var perFile: [URL: [TextEdit]] = [:]
        if let changes = edit["changes"].object {
            for (uri, list) in changes {
                guard let url = URL(string: uri)?.canonical else { continue }
                perFile[url, default: []] += (list.array ?? []).compactMap { service.lspEdit($0, url: url) }
            }
        }
        for (url, edits) in perFile { applyEdits(edits, to: url) }
        // Document changes are ordered: text edits and file operations can depend on each other.
        for change in edit["documentChanges"].array ?? [] {
            switch change["kind"].string {
            case "create":
                guard let url = change["uri"].string.flatMap(URL.init(string:))?.canonical,
                      !FileManager.default.fileExists(atPath: url.path) else { continue }
                do {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data().write(to: url, options: .withoutOverwriting)
                } catch { presentError(error); return }
            case "rename":
                guard let old = change["oldUri"].string.flatMap(URL.init(string:))?.canonical,
                      let new = change["newUri"].string.flatMap(URL.init(string:))?.canonical else { continue }
                if !moveItem(old, to: new) { return }
            case nil:
                guard let uri = change["textDocument"]["uri"].string, let url = URL(string: uri)?.canonical else { continue }
                applyEdits((change["edits"].array ?? []).compactMap { service.lspEdit($0, url: url) }, to: url)
            default:
                continue        // deletes aren't advertised as supported
            }
        }
    }

    /// Edits a file whether or not it's open; files without a tab are saved right away.
    func applyEdits(_ edits: [TextEdit], to url: URL) {
        guard !edits.isEmpty, let doc = document(for: url) else { return }
        guard doc.loadError == nil else { releaseIfHidden(doc); return }
        doc.apply(edits)
        releaseIfHidden(doc)
    }

    /// Whether the code a fix was made for is still exactly what the compiler saw.
    func canApply(_ fix: FixIt) -> Bool {
        var linesByFile: [URL: [String]] = [:]
        for edit in fix.edits {
            let url = edit.fileURL.canonical
            if linesByFile[url] == nil {
                guard let text = documents[url]?.text ?? (try? String(contentsOf: url, encoding: .utf8)) else { return false }
                linesByFile[url] = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            }
            guard let lines = linesByFile[url], let expected = edit.expectedLines,
                  edit.startLine >= 0, edit.endLine < lines.count, expected.count == edit.endLine - edit.startLine + 1,
                  Array(lines[edit.startLine...edit.endLine]) == expected else { return false }
        }
        return !fix.edits.isEmpty
    }

    func applyFixIt(_ fix: FixIt) {
        // The menu or popover may be showing an older copy of the fix: use where it is now.
        let known = issues.buildIssues.lazy.flatMap(\.fixIts).first { $0.id == fix.id }
        let fix = known ?? fix
        guard canApply(fix) else { closePopover(); NSSound.beep(); return }
        issues.removeFixIts(ofIssueWith: fix)
        let grouped = Dictionary(grouping: fix.edits, by: \.fileURL)
        for (url, edits) in grouped {
            applyEdits(edits, to: url.canonical)
        }
        closePopover()
    }

    func findInWorkspace(_ text: String) {
        find.query = text
        showNavigator(.find)
        find.search()
    }

    func runTest(atLine line: Int, in doc: EditorDocument) {
        guard let test = tests.test(at: line, in: doc.url) else { return }
        build.test(only: [test])
    }

    // MARK: File operations

    func createFile(named name: String, in folder: URL, contents: String) -> URL? {
        let url = folder.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            presentError(NSError(domain: "RustXcode", code: 1, userInfo: [NSLocalizedDescriptionKey: "“\(name)” already exists."]))
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        } catch { presentError(error); return nil }
        reloadTree()
        revealInNavigator(url)
        openFile(url, permanent: true, focus: true)
        return url
    }

    func createFolder(in folder: URL) {
        var url = folder.appendingPathComponent("New Group")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = folder.appendingPathComponent("New Group \(n)"); n += 1 }
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) } catch { presentError(error) }
        reloadTree()
        expandedFolders.insert(folder.canonical)
        navigatorSelection = url.canonical
    }

    func renameItem(_ url: URL, to newName: String) {
        let newURL = url.deletingLastPathComponent().appendingPathComponent(newName)
        guard newURL != url, !newName.isEmpty, !newName.contains("/"), newName != ".", newName != ".." else { return }
        moveItem(url, to: newURL)
    }

    /// Moves a file or folder and everything that refers to it or its contents.
    @discardableResult
    func moveItem(_ source: URL, to destination: URL) -> Bool {
        let old = source.canonical
        let new = destination.canonical
        do {
            try FileManager.default.moveItem(at: old, to: new)
        } catch { presentError(error); return false }
        func moved(_ url: URL) -> URL? {
            if url == old { return new }
            guard url.path.hasPrefix(old.path + "/") else { return nil }
            return URL(filePath: new.path + url.path.dropFirst(old.path.count), directoryHint: .notDirectory).canonical
        }
        for (oldURL, doc) in Array(documents) {
            guard let newURL = moved(oldURL) else { continue }
            documents.removeValue(forKey: oldURL)
            lsp.didClose(doc)
            doc.rename(to: newURL)
            documents[newURL] = doc
            lsp.didOpen(doc)
        }
        for p in panes.indices {
            for i in panes[p].tabs.indices {
                switch panes[p].tabs[i].content {
                case .file(let u): if let n = moved(u) { panes[p].tabs[i].content = .file(n) }
                case .comparison(let u): if let n = moved(u) { panes[p].tabs[i].content = .comparison(n) }
                default: break
                }
            }
        }
        for i in history.indices { if let n = moved(history[i].url) { history[i].url = n } }
        breakpoints = breakpoints.map { var b = $0; if let n = moved(b.fileURL) { b.fileURL = n }; return b }
        expandedFolders = Set(expandedFolders.map { moved($0) ?? $0 })
        if let n = navigatorSelection.flatMap(moved) { navigatorSelection = n }
        reloadTree()
        return true
    }

    func moveToTrash(_ urls: [URL]) {
        func isInside(_ file: URL, _ item: URL) -> Bool { file == item || file.path.hasPrefix(item.path + "/") }
        // Save first, so the copy in the Trash includes the latest edits.
        for doc in Array(documents.values) where doc.isDirty && urls.contains(where: { isInside(doc.url, $0.canonical) }) {
            if !save(doc) { return }
        }
        NSWorkspace.shared.recycle(urls) { [weak self] trashed, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error { self.presentError(error) }
                // Only forget what was really moved; the rest is still in the project.
                self.forgetItems(trashed.keys.map(\.canonical))
            }
        }
    }

    /// Closes tabs and removes breakpoints for deleted files and folders, without saving them back.
    func forgetItems(_ items: [URL]) {
        func isGone(_ file: URL) -> Bool { items.contains { file == $0 || file.path.hasPrefix($0.path + "/") } }
        for (url, doc) in documents where isGone(url) { doc.isDirty = false }
        for tab in panes.flatMap(\.tabs) where tab.content.documentURL.map(isGone) == true { closeTab(tab.id) }
        breakpoints.removeAll { isGone($0.fileURL) }
        reloadTree()
    }
}

/// Keeps one Workspace per project folder across window/scene re-creation.
@MainActor
final class WorkspaceRegistry {
    static let shared = WorkspaceRegistry()
    private var workspaces: [URL: Workspace] = [:]

    func workspace(for url: URL) -> Workspace {
        let key = url.canonical
        if let ws = workspaces[key] { return ws }
        let ws = Workspace(root: key)
        workspaces[key] = ws
        ws.start()
        return ws
    }

    func close(_ ws: Workspace) {
        ws.close()
        workspaces.removeValue(forKey: ws.rootURL)
    }

    var all: [Workspace] { Array(workspaces.values) }
}


extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}


extension Workspace {
    /// Insert `mod name;` into lib.rs/main.rs/mod.rs of the containing module (New File option).
    func addModDeclaration(_ module: String, inFolder folder: URL) {
        let candidates = ["mod.rs", "lib.rs", "main.rs"].map { folder.appendingPathComponent($0) }
            + [folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".rs")]
        guard let parent = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let doc = document(for: parent) else { return }
        let text = doc.text
        guard !text.contains("mod \(module);") else { return }
        // Insert after the last existing `mod x;` line, or at the top after use statements.
        let lines = text.components(separatedBy: "\n")
        var insertAt = 0
        for (i, l) in lines.enumerated() {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("mod ") || t.hasPrefix("pub mod ") || t.hasPrefix("use ") || t.hasPrefix("//!") { insertAt = i + 1 }
        }
        doc.apply([TextEdit(fileURL: parent, startLine: insertAt, startColumn: 0, endLine: insertAt, endColumn: 0, newText: "mod \(module);\n")])
        save(doc)
        releaseIfHidden(doc)
    }
}

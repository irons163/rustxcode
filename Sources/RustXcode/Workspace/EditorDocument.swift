import AppKit
import CryptoKit
import SwiftUI

enum DocumentError: LocalizedError {
    case notText(String)
    case unreadable(String)
    case changedOnDisk(String)

    var errorDescription: String? {
        switch self {
        case .notText(let name): return "“\(name)” is not a UTF-8 text file, so it can’t be edited."
        case .unreadable(let name): return "“\(name)” couldn’t be read when it was opened, so it won’t be overwritten."
        case .changedOnDisk(let name): return "“\(name)” was changed or deleted by another application."
        }
    }
}

/// An open source file: text storage, highlighting, undo stack and its editor view.
@MainActor
@Observable
final class EditorDocument: Identifiable {
    let id = UUID()
    private(set) var url: URL
    private(set) var language: SourceLanguage
    var isDirty = false
    /// The text as last read or saved, with \n line endings. Compiler checks describe this version.
    @ObservationIgnored private var savedText = ""
    var symbols: [OutlineSymbol] = []
    var symbolPath: [OutlineSymbol] = []
    var cursorLine = 0
    var cursorColumn = 0
    var selectionLength = 0
    private(set) var version = 0
    var loadError: String?
    var lineEnding = "\n"

    @ObservationIgnored let storage = NSTextStorage()
    @ObservationIgnored private(set) var highlighter: SyntaxHighlighter
    @ObservationIgnored let undoManager = UndoManager()
    @ObservationIgnored var lineIndex = LineIndex()
    @ObservationIgnored weak var workspace: Workspace?
    @ObservationIgnored private(set) var controller: EditorController!
    /// One editor view per editor pane showing this document; all share `storage`.
    @ObservationIgnored private var containers: [UUID: EditorContainerView] = [:]
    @ObservationIgnored private var activePane: UUID?
    @ObservationIgnored private var foldBlockCache: (version: Int, blocks: [FoldBlock]) = (-1, [])
    /// Extra line tints per editor view (Code Review's changed lines), keyed like `containers`.
    @ObservationIgnored var lineTints: [UUID: [Int: NSColor]] = [:] { didSet { refreshDecorations() } }
    static let defaultPane = UUID()
    @ObservationIgnored var fileModificationDate: Date?
    /// Digest of the file contents as last read or written, to notice outside changes.
    @ObservationIgnored private var diskDigest: SHA256.Digest?
    @ObservationIgnored private let symbolDebouncer = Debouncer(delay: 0.25)
    @ObservationIgnored var semanticRequestVersion = -1
    /// Per-line authors for Editor > Authors (from `git blame`).
    @ObservationIgnored var blame: [BlameLine] = [] { didSet { allContainers.forEach { $0.blameView.needsDisplay = true } } }

    // For views: the text itself isn't observed, so read `version` to update after each edit.
    var lineCount: Int { _ = version; return lineIndex.lineCount }
    var characterCount: Int { _ = version; return storage.length }

    var text: String { storage.string }
    var nsText: NSString { storage.string as NSString }
    /// The editor view the user last worked in (the one completion, navigation and selection apply to).
    var textView: CodeTextView? { activeContainer?.textView }
    var gutter: GutterView? { activeContainer?.gutter }
    var hasView: Bool { !containers.isEmpty }
    var allContainers: [EditorContainerView] { Array(containers.values) }
    var allTextViews: [CodeTextView] { containers.values.map(\.textView) }
    private var activeContainer: EditorContainerView? {
        if let activePane, let c = containers[activePane] { return c }
        return containers.values.first
    }

    /// Multi-line blocks that can be folded, recomputed lazily per text version.
    var foldBlocks: [FoldBlock] {
        if foldBlockCache.version != version {
            foldBlockCache = (version, language == .plain ? [] : FoldingAnalyzer.blocks(tokens: highlighter.tokens, text: nsText, lineIndex: lineIndex))
        }
        return foldBlockCache.blocks
    }
    var name: String { url.lastPathComponent }

    init(url: URL, workspace: Workspace?) {
        self.url = url.canonical
        self.workspace = workspace
        self.language = SourceLanguage(url: url)
        self.highlighter = SyntaxHighlighter(language: SourceLanguage(url: url))
        self.controller = EditorController(document: self)
        storage.delegate = controller
        load()
    }

    private func load() {
        do {
            let data = try Data(contentsOf: url)
            // Never decode lossily: saving would replace the original bytes.
            guard var string = String(data: data, encoding: .utf8), !data.prefix(8192).contains(0) else {
                throw DocumentError.notText(name)
            }
            diskDigest = SHA256.hash(data: data)
            if string.contains("\r\n") { lineEnding = "\r\n"; string = string.replacingOccurrences(of: "\r\n", with: "\n") }
            fileModificationDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            savedText = string
            setTextWithoutUndo(string)
        } catch {
            loadError = error.localizedDescription
        }
    }

    func setTextWithoutUndo(_ string: String) {
        if version > 0, !nsText.isEqual(to: string) {        // not the first load
            workspace?.moveLineMarkers(in: url, using: LineMap(old: text, new: string))
        }
        controller.suppressEditTracking = true
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: string)
        storage.endEditing()
        controller.suppressEditTracking = false
        lineIndex.rebuild(nsText)
        highlighter.updateFonts()
        highlighter.highlightAll(storage)
        for tv in allTextViews {
            tv.codeLayout?.unfoldAll()
            tv.lineIndex = lineIndex
        }
        version += 1
        reparseSymbols(immediately: true)
    }

    /// Reload from disk if changed externally and there are no unsaved edits.
    func reloadIfChangedOnDisk() {
        guard !isDirty, loadError == nil else { return }
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard let date, date != fileModificationDate else { return }
        guard let data = try? Data(contentsOf: url) else { return }
        guard var string = String(data: data, encoding: .utf8) else { return }
        lineEnding = string.contains("\r\n") ? "\r\n" : "\n"
        if lineEnding == "\r\n" { string = string.replacingOccurrences(of: "\r\n", with: "\n") }
        fileModificationDate = date
        diskDigest = SHA256.hash(data: data)
        let changedOutside = !(string as NSString).isEqual(to: savedText)
        savedText = string
        defer { if changedOutside { workspace?.lsp.filesChangedOutside() } }
        guard !nsText.isEqual(to: string) else { return }
        let sel = textView?.selectedRange()
        setTextWithoutUndo(string)
        undoManager.removeAllActions()
        if let sel, NSMaxRange(sel) <= storage.length { textView?.setSelectedRange(sel) }
        workspace?.documentContentReplaced(self)
    }

    /// Where positions in the file as last read or saved are in the editor now.
    var linesSinceSave: LineMap { LineMap(old: savedText, new: text) }

    /// The reverse: where lines in the editor are in the file as last read or saved.
    var linesBeforeEdits: LineMap { LineMap(old: text, new: savedText) }

    /// Whether the file no longer holds what was last read or written here.
    var hasChangedOnDisk: Bool {
        guard let data = try? Data(contentsOf: url) else { return !FileManager.default.fileExists(atPath: url.path) }
        return SHA256.hash(data: data) != diskDigest
    }

    /// Throw away unsaved edits and show the file's contents again.
    func revertToDisk() throws {
        let data = try Data(contentsOf: url)
        guard String(data: data, encoding: .utf8) != nil else { throw DocumentError.notText(name) }
        isDirty = false
        fileModificationDate = nil
        reloadIfChangedOnDisk()
    }

    /// Throws `changedOnDisk` instead of overwriting someone else's changes unless `overwriting` is set.
    func save(overwriting: Bool = false) throws {
        guard loadError == nil else { throw DocumentError.unreadable(name) }
        if !overwriting, hasChangedOnDisk { throw DocumentError.changedOnDisk(name) }
        if AppSettings.shared.trimTrailingWhitespace { trimTrailingWhitespace() }
        var output = text
        if lineEnding != "\n" { output = output.replacingOccurrences(of: "\n", with: lineEnding) }
        let data = Data(output.utf8)
        try data.write(to: url, options: .atomic)
        savedText = text
        diskDigest = SHA256.hash(data: data)
        fileModificationDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        isDirty = false
        workspace?.documentDidSave(self)
    }

    private func trimTrailingWhitespace() {
        let ns = nsText
        guard let regex = try? NSRegularExpression(pattern: "[ \\t]+$", options: [.anchorsMatchLines]) else { return }
        let caret = textView?.selectedRange().location ?? -1
        let matches = regex.matches(in: ns as String, range: NSRange(location: 0, length: ns.length))
            .filter { !(caret >= $0.range.location && caret <= NSMaxRange($0.range)) }
        guard !matches.isEmpty else { return }
        if let tv = textView {
            let ranges = matches.map { NSValue(range: $0.range) }
            guard tv.shouldChangeText(inRanges: ranges, replacementStrings: Array(repeating: "", count: ranges.count)) else { return }
            storage.beginEditing()
            for m in matches.reversed() { storage.replaceCharacters(in: m.range, with: "") }
            storage.endEditing()
            tv.didChangeText()
        }
    }

    func rename(to newURL: URL) {
        url = newURL.canonical
        let newLanguage = SourceLanguage(url: newURL)
        if newLanguage != language {
            language = newLanguage
            highlighter = SyntaxHighlighter(language: newLanguage)
            highlighter.highlightAll(storage)
            allTextViews.forEach { $0.language = newLanguage }
        }
    }

    // MARK: View

    func makeEditorView() -> EditorContainerView { makeEditorView(pane: Self.defaultPane) }

    /// The editor view for a pane, created on first use. Each view has its own layout manager,
    /// selection, scroll position and folds; edits and undo are shared through the text storage.
    func makeEditorView(pane: UUID) -> EditorContainerView {
        if let existing = containers[pane] { return existing }
        let view = EditorContainerView(document: self, pane: pane)
        containers[pane] = view
        if activePane == nil || containers[activePane!] == nil { activePane = pane }
        view.textView.lineIndex = lineIndex
        view.textView.language = language
        view.textView.codeDelegate = controller
        view.textView.delegate = controller
        view.textView.foldBlocksProvider = { [weak self] in self?.foldBlocks ?? [] }
        view.gutter.gutterDelegate = controller
        refreshDecorations()
        return view
    }

    func activate(pane: UUID) {
        if containers[pane] != nil { activePane = pane }
    }

    func removeEditorView(pane: UUID) {
        guard let view = containers.removeValue(forKey: pane) else { return }
        view.tearDown()
        lineTints[pane] = nil
        if activePane == pane { activePane = containers.keys.first }
    }

    var paneIDs: Set<UUID> { Set(containers.keys) }

    func applySettings() {
        highlighter.updateFonts()
        highlighter.highlightAll(storage)
        allContainers.forEach { $0.applySettings() }
    }

    /// Called from `didProcessEditing`, before layout managers see the edit.
    func adjustFolds(editedRange: NSRange, delta: Int) {
        let oldRange = NSRange(location: editedRange.location, length: max(0, editedRange.length - delta))
        for tv in allTextViews { tv.codeLayout?.adjustFolds(forEdit: oldRange, newLength: editedRange.length) }
    }

    // MARK: Changes

    func noteTextChanged(editedRange: NSRange, delta: Int) {
        lineIndex.rebuild(nsText)
        highlighter.didEdit(storage, editedRange: editedRange, delta: delta)
        for c in allContainers {
            c.textView.lineIndex = lineIndex
            c.textView.codeLayout?.flushFoldInvalidations()
            c.gutter.updateThickness()
            c.gutter.needsDisplay = true
            c.minimap.needsDisplay = true
            c.blameView.needsDisplay = true
        }
        version += 1
        updateDirty()
        reparseSymbols(immediately: false)
        workspace?.documentDidChange(self)
    }

    /// Undoing, or cancelling input, can bring the saved text back. Compare exactly: Swift's `==`
    /// treats some different characters as equal, and those changes would never be saved.
    private func updateDirty() {
        let dirty = !nsText.isEqual(to: savedText)
        if isDirty != dirty { isDirty = dirty }
    }

    func reparseSymbols(immediately: Bool) {
        let work = { [weak self] in
            guard let self else { return }
            if self.language == .rust {
                self.symbols = RustOutline.parse(tokens: self.highlighter.tokens, text: self.nsText)
            } else if self.language == .markdown {
                self.symbols = Self.markdownOutline(self.nsText)
            } else {
                self.symbols = []
            }
            self.updateSymbolPath()
            self.workspace?.documentSymbolsChanged(self)
        }
        if immediately { work() } else { symbolDebouncer.schedule(work) }
    }

    private static func markdownOutline(_ text: NSString) -> [OutlineSymbol] {
        var result: [OutlineSymbol] = []
        var idx = 0
        text.enumerateLines { line, _ in
            if line.hasPrefix("#") {
                let title = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                result.append(OutlineSymbol(id: "h\(idx)", name: title, kind: .mark, range: NSRange(location: 0, length: 0), nameRange: NSRange(location: 0, length: 0)))
            }
            idx += 1
        }
        return result
    }

    func updateSelection() {
        guard let tv = textView else { return }
        let sel = tv.selectedRange()
        let pos = lineIndex.position(of: sel.location)
        cursorLine = pos.line
        cursorColumn = pos.column
        selectionLength = sel.length
        updateSymbolPath()
    }

    private func updateSymbolPath() {
        let loc = textView?.selectedRange().location ?? 0
        let path = symbols.innermost(containing: loc)
        if path.map(\.id) != symbolPath.map(\.id) { symbolPath = path }
    }

    /// Push issues, breakpoints, tests and debugger state into the AppKit views.
    func refreshDecorations() {
        guard !containers.isEmpty, let ws = workspace else { return }
        let annotations = ws.annotations(for: url)
        let pc = ws.debugger.currentLine(for: url)
        let breakpoints = ws.breakpointLines(for: url)
        let tests = ws.tests.gutterStatuses(for: self)
        let changes = ws.git.lineChanges[url] ?? [:]
        let coverage = AppSettings.shared.showCodeCoverage ? (ws.coverage[url]?.lines ?? [:]) : [:]
        var uncovered: [Int: NSColor] = [:]
        for (line, count) in coverage where count == 0 { uncovered[line] = EditorTheme.uncoveredLine }
        for (key, container) in containers {
            let tv = container.textView
            tv.annotations = annotations
            tv.debugLine = pc?.line
            tv.debugMessage = pc?.message ?? ""
            container.gutter.debugLine = pc?.line
            container.gutter.breakpoints = breakpoints
            container.gutter.breakpointsActive = ws.breakpointsActive
            container.gutter.tests = tests
            container.gutter.changes = changes
            container.gutter.coverage = coverage
            tv.lineBackgrounds = uncovered.merging(lineTints[key] ?? [:]) { $1 }
        }
    }

    // MARK: Positions

    func offset(line: Int, column: Int) -> Int {
        lineIndex.offset(line: line, column: column, in: nsText)
    }

    func lspPosition(_ offset: Int) -> JSON {
        let p = lineIndex.position(of: offset)
        return ["line": .int(p.line), "character": .int(p.column)]
    }

    func offset(lsp position: JSON) -> Int {
        offset(line: position["line"].int ?? 0, column: position["character"].int ?? 0)
    }

    func range(lsp range: JSON) -> NSRange {
        let s = offset(lsp: range["start"]), e = offset(lsp: range["end"])
        return NSRange(location: min(s, e), length: abs(e - s))
    }

    /// Apply edits as a single undoable change.
    func apply(_ edits: [TextEdit]) {
        let resolved = edits.map { e -> (NSRange, String) in
            let s = offset(line: e.startLine, column: e.startColumn)
            let end = offset(line: e.endLine, column: e.endColumn)
            return (NSRange(location: s, length: max(0, end - s)), e.newText)
        }.sorted { $0.0.location > $1.0.location }
        guard !resolved.isEmpty else { return }
        if let tv = textView {
            let ranges = resolved.map { NSValue(range: $0.0) }
            guard tv.shouldChangeText(inRanges: ranges, replacementStrings: resolved.map(\.1)) else { return }
            storage.beginEditing()
            for (r, s) in resolved { storage.replaceCharacters(in: r, with: NSAttributedString(string: s, attributes: highlighter.baseAttributes)) }
            storage.endEditing()
            tv.didChangeText()
        } else {
            let ns = NSMutableString(string: text)
            for (r, s) in resolved where NSMaxRange(r) <= ns.length { ns.replaceCharacters(in: r, with: s) }
            setTextWithoutUndo(ns as String)
            updateDirty()
            workspace?.documentDidChange(self)
        }
    }
}

/// AppKit delegate glue between the text system and the workspace.
@MainActor
final class EditorController: NSObject, NSTextViewDelegate, NSTextStorageDelegate, CodeTextViewDelegate, GutterDelegate {
    unowned let document: EditorDocument
    var suppressEditTracking = false
    private var pendingRange: NSRange?
    private var pendingDelta = 0
    lazy var completion = CompletionController(document: document)

    init(document: EditorDocument) {
        self.document = document
    }

    // NSTextStorageDelegate
    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            guard !suppressEditTracking else { return }
            document.adjustFolds(editedRange: editedRange, delta: delta)
            if let p = pendingRange {
                // Merge with the previous un-flushed edit (expressed in current coordinates).
                let shifted = p.location >= editedRange.location ? NSRange(location: p.location + delta, length: p.length) : p
                pendingRange = NSUnionRange(shifted, editedRange)
            } else {
                pendingRange = editedRange
            }
            pendingDelta += delta
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.flush() } }
        }
    }

    func flush() {
        guard let range = pendingRange else { return }
        pendingRange = nil
        let delta = pendingDelta
        pendingDelta = 0
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: document.storage.length))
        document.noteTextChanged(editedRange: NSRange(location: clamped.location, length: clamped.length), delta: delta)
    }

    // NSTextViewDelegate
    func undoManager(for view: NSTextView) -> UndoManager? { document.undoManager }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard let replacementString else { return true }
        let ns = document.nsText
        guard NSMaxRange(affectedCharRange) <= ns.length else { return true }
        let removed = ns.substring(with: affectedCharRange)
        let removedLines = removed.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        let addedLines = replacementString.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        if removedLines != addedLines {
            var line = document.lineIndex.line(at: affectedCharRange.location)
            // Whole lines inserted at the start of a line push that line down, too.
            let location = affectedCharRange.location
            if affectedCharRange.length == 0, replacementString.hasSuffix("\n"),
               location == 0 || ns.character(at: location - 1) == 10 { line -= 1 }
            document.workspace?.shiftLineMarkers(in: document.url, afterLine: line, removed: removedLines, added: addedLines)
        }
        return true
    }

    func textDidChange(_ notification: Notification) {
        flush()
        completion.textDidChange()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if let tv = notification.object as? CodeTextView, let pane = tv.editorContainer?.paneID, tv.window?.firstResponder === tv {
            document.activate(pane: pane)
        }
        // Only react for the view that owns the selection change.
        if let tv = notification.object as? CodeTextView, tv !== document.textView {
            tv.enclosingScrollView?.verticalRulerView?.needsDisplay = true
            tv.needsDisplay = true
            return
        }
        document.updateSelection()
        document.gutter?.needsDisplay = true
        document.textView?.needsDisplay = true
        completion.selectionDidChange()
        document.workspace?.cursorMoved(in: document)
    }

    func textView(_ textView: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        let custom = NSMenu()
        let ws = document.workspace
        let doc = document
        custom.addItem(ClosureMenuItem(title: "Jump to Definition") { ws?.jumpToDefinition(in: doc, at: charIndex) })
        custom.addItem(ClosureMenuItem(title: "Show Quick Help") { ws?.showQuickHelpPopover(in: doc, at: charIndex) })
        custom.addItem(ClosureMenuItem(title: "Rename…") { ws?.beginRename(in: doc, at: charIndex) })
        custom.addItem(ClosureMenuItem(title: "Edit All in Scope") {
            textView.setSelectedRange(NSRange(location: charIndex, length: 0))
            ws?.editAllInScope()
        })
        custom.addItem(ClosureMenuItem(title: "Find Selected Symbol in Workspace") {
            if let r = (textView as? CodeTextView)?.identifierRange(at: charIndex) {
                ws?.findInWorkspace(doc.nsText.substring(with: r))
            }
        })
        custom.addItem(.separator())
        custom.addItem(ClosureMenuItem(title: "Reveal in Project Navigator") { ws?.revealInNavigator(doc.url) })
        custom.addItem(ClosureMenuItem(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([doc.url]) })
        custom.addItem(.separator())
        for item in menu.items where ["Cut", "Copy", "Paste"].contains(item.title) {
            custom.addItem(item.copy() as! NSMenuItem)
        }
        return custom
    }

    // CodeTextViewDelegate
    func codeTextViewRequestCompletion(_ view: CodeTextView, explicit: Bool) {
        completion.request(explicit: explicit)
    }

    func codeTextView(_ view: CodeTextView, jumpToDefinitionAt offset: Int) {
        document.workspace?.jumpToDefinition(in: document, at: offset)
    }

    func codeTextView(_ view: CodeTextView, showQuickHelpAt offset: Int) {
        document.workspace?.showQuickHelpPopover(in: document, at: offset)
    }

    func codeTextView(_ view: CodeTextView, didClick annotation: LineAnnotation, in rect: NSRect) {
        document.workspace?.showIssuePopover(for: annotation, in: document, rect: rect)
    }

    func codeTextViewReindentRange(_ view: CodeTextView, lines: ClosedRange<Int>) -> [Int]? {
        // Compute brace depth at the start of each requested line from lexical tokens.
        let text = document.nsText
        let index = document.lineIndex
        var depthAtLine: [Int] = []
        var depth = 0
        var tokenIdx = 0
        let tokens = document.highlighter.tokens
        for line in 0...lines.upperBound {
            let start = index.lineStart(line)
            while tokenIdx < tokens.count, tokens[tokenIdx].location < start {
                let t = tokens[tokenIdx]
                if t.kind == .punctuation, t.length == 1 {
                    let ch = text.character(at: t.location)
                    if ch == 123 || ch == 40 || ch == 91 { depth += 1 } else if ch == 125 || ch == 41 || ch == 93 { depth = max(0, depth - 1) }
                }
                tokenIdx += 1
            }
            if line >= lines.lowerBound {
                let content = index.contentRange(ofLine: line, in: text)
                let trimmed = text.substring(with: content).trimmingCharacters(in: .whitespaces)
                var d = depth
                if let first = trimmed.first, "}])".contains(first) { d -= 1 }
                depthAtLine.append(max(0, d))
            }
        }
        return depthAtLine
    }

    // GutterDelegate
    func gutterToggleBreakpoint(line: Int) { document.workspace?.toggleBreakpoint(url: document.url, line: line) }
    func gutterSetBreakpointEnabled(line: Int, enabled: Bool) { document.workspace?.setBreakpoint(url: document.url, line: line, enabled: enabled) }
    func gutterRemoveBreakpoint(line: Int) { document.workspace?.removeBreakpoint(url: document.url, line: line) }
    func gutterRunTest(line: Int) { document.workspace?.runTest(atLine: line, in: document) }
    func gutterEditBreakpoint(line: Int, rect: NSRect, in view: NSView) {
        guard let ws = document.workspace, let bp = ws.breakpoint(url: document.url, line: line) else { return }
        ws.showPopover(BreakpointEditorView(breakpointID: bp.id), relativeTo: rect, of: view, edge: .maxX)
    }
}

/// Container hosting the scroll view (with gutter) for a document.
final class EditorContainerView: NSView {
    let paneID: UUID
    let scrollView: NSScrollView
    let textView: CodeTextView
    let gutter: GutterView
    let minimap = MinimapView()
    let blameView = BlameView()
    private var minimapWidth: NSLayoutConstraint!
    private var blameWidth: NSLayoutConstraint!
    private var observers: [NSObjectProtocol] = []

    @MainActor
    init(document: EditorDocument, pane: UUID) {
        paneID = pane
        let (scroll, tv) = CodeTextView.make(storage: document.storage)
        scrollView = scroll
        textView = tv
        gutter = GutterView(textView: tv)
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        scroll.verticalRulerView = gutter
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        minimap.translatesAutoresizingMaskIntoConstraints = false
        minimap.textView = tv
        tv.editorContainer = self
        minimap.tokensProvider = { [weak document] in document?.highlighter.tokens ?? [] }
        blameView.translatesAutoresizingMaskIntoConstraints = false
        blameView.textView = tv
        blameView.linesProvider = { [weak document] in document?.blame ?? [] }
        blameView.onClick = { [weak document, weak blameView] line, rect in
            guard let document, let blameView, let ws = document.workspace else { return }
            ws.showPopover(CommitPopoverView(line: line, url: document.url), relativeTo: rect, of: blameView, edge: .minX)
        }
        addSubview(scroll)
        addSubview(blameView)
        addSubview(minimap)
        minimapWidth = minimap.widthAnchor.constraint(equalToConstant: AppSettings.shared.showMinimap ? 110 : 0)
        blameWidth = blameView.widthAnchor.constraint(equalToConstant: AppSettings.shared.showAuthors ? 190 : 0)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: blameView.leadingAnchor),
            blameView.trailingAnchor.constraint(equalTo: minimap.leadingAnchor),
            blameView.topAnchor.constraint(equalTo: topAnchor),
            blameView.bottomAnchor.constraint(equalTo: bottomAnchor),
            blameWidth,
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            minimap.trailingAnchor.constraint(equalTo: trailingAnchor),
            minimap.topAnchor.constraint(equalTo: topAnchor),
            minimap.bottomAnchor.constraint(equalTo: bottomAnchor),
            minimapWidth,
        ])
        minimap.isHidden = !AppSettings.shared.showMinimap
        blameView.isHidden = !AppSettings.shared.showAuthors
        appearance = AppSettings.shared.editorAppearance
        observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.gutter.needsDisplay = true
                self?.textView.needsDisplay = true
                self?.minimap.needsDisplay = true
                self?.blameView.needsDisplay = true
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: tv, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.gutter.needsDisplay = true
                self?.minimap.needsDisplay = true
            }
        })
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// Detach this view's layout manager from the shared text storage.
    @MainActor
    func tearDown() {
        removeFromSuperview()
        if let lm = textView.layoutManager { textView.textStorage?.removeLayoutManager(lm) }
    }

    @MainActor
    func applySettings() {
        appearance = AppSettings.shared.editorAppearance
        textView.font = EditorTheme.font()
        textView.updateTypingAttributes()
        textView.applyWrapping(AppSettings.shared.wrapLines)
        scrollView.backgroundColor = EditorTheme.background
        minimap.isHidden = !AppSettings.shared.showMinimap
        minimapWidth.constant = AppSettings.shared.showMinimap ? 110 : 0
        minimap.needsDisplay = true
        blameView.isHidden = !AppSettings.shared.showAuthors
        blameWidth.constant = AppSettings.shared.showAuthors ? 190 : 0
        blameView.needsDisplay = true
        gutter.updateThickness()
        gutter.needsDisplay = true
        textView.needsDisplay = true
    }
}

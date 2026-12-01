import Foundation
import SwiftUI

struct CompletionItem: Identifiable {
    let id: Int
    var label: String
    var kind: Int
    var detail: String?
    var labelDetail: String?
    var documentation: String?
    var sortText: String
    var filterText: String
    var insertText: String
    var isSnippet: Bool
    var editRange: NSRange?
    var additionalEdits: [TextEdit]
    var deprecated: Bool
    var raw: JSON

    var badge: (String, Color) {
        switch kind {
        case 2: return ("M", Color(nsColor: NSColor(hex: 0x3B7CF5)))
        case 3, 4: return ("f", Color(nsColor: NSColor(hex: 0x3B7CF5)))
        case 5, 10: return ("P", Color(nsColor: NSColor(hex: 0x3FA79B)))
        case 6: return ("V", Color(nsColor: NSColor(hex: 0x3FA79B)))
        case 7, 22: return ("S", Color(nsColor: NSColor(hex: 0xA25BD9)))
        case 8: return ("Tr", Color(nsColor: NSColor(hex: 0xC2539B)))
        case 9: return ("{}", Color(nsColor: NSColor(hex: 0x7C8590)))
        case 13: return ("E", Color(nsColor: NSColor(hex: 0xA25BD9)))
        case 14: return ("K", Color(nsColor: NSColor(hex: 0x8E8E93)))
        case 15: return ("{}", Color(nsColor: NSColor(hex: 0xE8892E)))
        case 20: return ("C", Color(nsColor: NSColor(hex: 0x3FA79B)))
        case 21: return ("K", Color(nsColor: NSColor(hex: 0x3FA79B)))
        case 25: return ("T", Color(nsColor: NSColor(hex: 0xA25BD9)))
        case 24: return ("Op", Color(nsColor: NSColor(hex: 0x8E8E93)))
        default: return ("•", Color(nsColor: NSColor(hex: 0x8E8E93)))
        }
    }
}

struct CompletionResult {
    var items: [CompletionItem]
    var isIncomplete: Bool
}

struct LSPLocation {
    var url: URL
    var range: JSON
}

struct ProgressInfo {
    var title: String
    var message: String?
    var percentage: Int?
}

/// rust-analyzer integration for one workspace.
@MainActor
@Observable
final class LanguageService {
    enum State: Equatable { case stopped, starting, indexing, ready, unavailable(String) }

    var state: State = .stopped
    var progress: [String: ProgressInfo] = [:]
    var lastMessage: String?
    var quiescent = false
    var needsInstall = false
    var isInstalling = false
    var version: String?

    @ObservationIgnored private var client: LSPClient?
    @ObservationIgnored private var opened: [URL: Int] = [:]
    @ObservationIgnored private var tokenTypes: [String] = []
    @ObservationIgnored private var tokenModifiers: [String] = []
    @ObservationIgnored private var pendingChanges: Set<URL> = []
    @ObservationIgnored private let changeDebouncer = Debouncer(delay: 0.12)
    @ObservationIgnored private let semanticDebouncer = Debouncer(delay: 0.35)
    /// False from a save until the compiler check it starts has finished.
    @ObservationIgnored private var checksAreCurrent = false
    /// A check was asked for; one that's already running doesn't count when it ends.
    @ObservationIgnored private var isAwaitingCheck = false
    /// Rust files without an editor that changed since the last check started.
    @ObservationIgnored private var changedSinceCheck: Set<URL> = []
    @ObservationIgnored private var completionRequestID: Int?
    @ObservationIgnored private var restartCount = 0
    @ObservationIgnored weak var workspace: Workspace?
    @ObservationIgnored var log = ""
    let root: URL

    init(root: URL) {
        self.root = root
    }

    var isRunning: Bool { client?.isRunning ?? false }

    var activeProgress: ProgressInfo? {
        progress.values.sorted { ($0.percentage ?? 0) < ($1.percentage ?? 0) }.first
    }

    // MARK: Lifecycle

    func start() {
        guard AppSettings.shared.enableRustAnalyzer else { state = .unavailable("rust-analyzer disabled in Settings"); return }
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("Cargo.toml").path) else {
            state = .unavailable("No Cargo.toml"); return
        }
        guard let exe = AppSettings.shared.resolvedRustAnalyzer else {
            state = .unavailable("rust-analyzer not found")
            needsInstall = ShellEnvironment.which("rustup") != nil
            return
        }
        state = .starting
        let root = self.root
        Task {
            // The rustup proxy exists even when the component isn't installed; probe it first.
            let probe = await ProcessRunner.capture(exe, ["--version"], in: root, timeout: 20)
            guard probe.status == 0 else {
                let message = (probe.stderr + probe.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
                needsInstall = message.contains("Unknown binary") || message.contains("not installed") || message.contains("component")
                state = .unavailable(needsInstall ? "rust-analyzer is not installed" : message)
                return
            }
            needsInstall = false
            version = probe.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            launch(exe)
        }
    }

    /// `rustup component add rust-analyzer`, then start the server.
    func installRustAnalyzer() {
        guard let rustup = ShellEnvironment.which("rustup") else { return }
        isInstalling = true
        lastMessage = "Installing rust-analyzer…"
        Task {
            let r = await ProcessRunner.capture(rustup, ["component", "add", "rust-analyzer"], in: root, timeout: 600)
            isInstalling = false
            if r.status == 0 {
                lastMessage = nil
                restartCount = 0
                start()
            } else {
                lastMessage = ANSIRenderer.stripped(r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private func launch(_ exe: String) {
        let client = LSPClient()
        client.onNotification = { [weak self] m, p in self?.handleNotification(m, p) }
        client.onRequest = { [weak self] m, p in self?.handleRequest(m, p) ?? .null }
        client.onLog = { [weak self] text in
            guard let self else { return }
            self.log += text
            if self.log.count > 200_000 { self.log = String(self.log.suffix(100_000)) }
        }
        client.onExit = { [weak self] status in
            guard let self, self.client === client else { return }
            self.client = nil
            self.opened.removeAll()
            self.progress.removeAll()
            if status != 0 && self.restartCount < 3 && self.state != .stopped {
                self.restartCount += 1
                self.state = .starting
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.start() }
            } else if self.state != .stopped {
                self.state = .unavailable("rust-analyzer exited (\(status))")
            }
        }
        do {
            try client.start(executable: exe, directory: root)
        } catch {
            state = .unavailable(error.localizedDescription)
            return
        }
        self.client = client
        state = .starting
        Task { await initialize(client) }
    }

    func stop() {
        state = .stopped
        client?.shutdown()
        client = nil
        opened.removeAll()
        progress.removeAll()
    }

    func restart() {
        stop()
        restartCount = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.start() }
    }

    private var initializationOptions: JSON {
        [
            "checkOnSave": true,
            "check": ["command": .string(AppSettings.shared.checkCommand)],
            "cargo": ["buildScripts": ["enable": true]],
            "procMacro": ["enable": true],
            "completion": [
                "callable": ["snippets": "fill_arguments"],
                "postfix": ["enable": true],
                "autoimport": ["enable": true],
            ],
            "inlayHints": ["typeHints": ["enable": false], "parameterHints": ["enable": false], "chainingHints": ["enable": false]],
            "lens": ["enable": false],
            "semanticHighlighting": ["strings": ["enable": false], "punctuation": ["enable": false], "operator": ["enable": false]],
        ]
    }

    private func initialize(_ client: LSPClient) async {
        let tokenTypeList: [JSON] = ["namespace", "type", "class", "enum", "interface", "struct", "typeParameter", "parameter", "variable",
                                     "property", "enumMember", "event", "function", "method", "macro", "keyword", "modifier", "comment",
                                     "string", "number", "regexp", "operator", "decorator"]
        let params: JSON = [
            "processId": .int(Int(ProcessInfo.processInfo.processIdentifier)),
            "clientInfo": ["name": "RustXcode", "version": "1.0"],
            "rootUri": .string(root.absoluteString),
            "workspaceFolders": [["uri": .string(root.absoluteString), "name": .string(root.lastPathComponent)]],
            "initializationOptions": initializationOptions,
            "capabilities": [
                "general": ["positionEncodings": ["utf-16"]],
                "window": ["workDoneProgress": true, "showMessage": [:]],
                "workspace": [
                    "applyEdit": true,
                    "configuration": true,
                    "workspaceFolders": true,
                    "symbol": [:],
                    "semanticTokens": ["refreshSupport": true],
                    "workspaceEdit": ["documentChanges": true, "resourceOperations": ["create", "rename"]],
                ],
                "textDocument": [
                    "synchronization": ["didSave": true, "dynamicRegistration": false],
                    "completion": [
                        "completionItem": [
                            "snippetSupport": true,
                            "documentationFormat": ["markdown", "plaintext"],
                            "deprecatedSupport": true,
                            "labelDetailsSupport": true,
                            "resolveSupport": ["properties": ["documentation", "detail", "additionalTextEdits"]],
                        ],
                        "contextSupport": true,
                    ],
                    "hover": ["contentFormat": ["markdown", "plaintext"]],
                    "definition": ["linkSupport": true],
                    "references": [:],
                    "documentSymbol": ["hierarchicalDocumentSymbolSupport": true],
                    "documentHighlight": [:],
                    "formatting": [:],
                    "rename": ["prepareSupport": true],
                    "codeAction": [
                        "codeActionLiteralSupport": ["codeActionKind": ["valueSet": ["", "quickfix", "refactor", "refactor.extract", "refactor.inline", "refactor.rewrite", "source"]]],
                        "resolveSupport": ["properties": ["edit"]],
                        "dataSupport": true,
                    ],
                    "publishDiagnostics": ["relatedInformation": true, "versionSupport": true],
                    "semanticTokens": [
                        "requests": ["full": true, "range": false],
                        "tokenTypes": .array(tokenTypeList),
                        "tokenModifiers": ["declaration", "definition", "readonly", "static", "deprecated", "abstract", "async", "modification", "documentation", "defaultLibrary"],
                        "formats": ["relative"],
                        "multilineTokenSupport": false,
                        "overlappingTokenSupport": false,
                    ],
                ],
                "experimental": ["serverStatusNotification": true],
            ],
        ]
        do {
            let result = try await client.request("initialize", params)
            let legend = result["capabilities"]["semanticTokensProvider"]["legend"]
            tokenTypes = legend["tokenTypes"].array?.compactMap(\.string) ?? []
            tokenModifiers = legend["tokenModifiers"].array?.compactMap(\.string) ?? []
            client.notify("initialized", [:])
            state = .indexing
            for doc in workspace?.openDocuments ?? [] { didOpen(doc) }
        } catch {
            state = .unavailable("initialize failed: \(error)")
        }
    }

    // MARK: Server messages

    private func handleRequest(_ method: String, _ params: JSON) -> JSON {
        switch method {
        case "workspace/configuration":
            let items = params["items"].array ?? []
            return .array(items.map { item in
                if item["section"].string == "rust-analyzer" { return initializationOptions }
                return .null
            })
        case "workspace/applyEdit":
            workspace?.applyWorkspaceEdit(params["edit"], service: self)
            return ["applied": true]
        case "workspace/semanticTokens/refresh":
            for doc in workspace?.openDocuments ?? [] { scheduleSemanticTokens(doc) }
            return .null
        default:
            return .null
        }
    }

    private func handleNotification(_ method: String, _ params: JSON) {
        switch method {
        case "textDocument/publishDiagnostics":
            guard let uri = params["uri"].string, let url = URL(string: uri)?.canonical else { return }
            // Compiler checks read the saved file, so move what they found to where that code is now.
            let doc = workspace?.documents[url]
            let map = doc?.isDirty == true ? doc?.linesSinceSave : nil
            let issues = (params["diagnostics"].array ?? []).compactMap { d -> Issue? in
                guard var issue = issue(from: d, url: url) else { return nil }
                if let map, let source = d["source"].string, source != "rust-analyzer" {
                    let length = issue.endLine - issue.line
                    issue.line = map.nearest(issue.line)
                    issue.endLine = issue.line + length
                }
                return issue
            }
            workspace?.issues.setLive(issues, for: url)
        case "$/progress":
            let token = params["token"].string ?? params["token"].int.map(String.init) ?? "?"
            let value = params["value"]
            if token.contains("flycheck") {
                if value["kind"].string == "begin" { isAwaitingCheck = false; changedSinceCheck = [] }
                checksAreCurrent = value["kind"].string == "end" && !isAwaitingCheck
            }
            switch value["kind"].string {
            case "begin":
                progress[token] = ProgressInfo(title: value["title"].string ?? "", message: value["message"].string, percentage: value["percentage"].int)
            case "report":
                if var p = progress[token] {
                    if let m = value["message"].string { p.message = m }
                    if let pc = value["percentage"].int { p.percentage = pc }
                    progress[token] = p
                }
            case "end":
                progress.removeValue(forKey: token)
            default: break
            }
        case "experimental/serverStatus":
            quiescent = params["quiescent"].bool ?? false
            if quiescent, state == .indexing || state == .starting { state = .ready }
            if let m = params["message"].string, !m.isEmpty { lastMessage = m }
            if quiescent {
                for doc in workspace?.openDocuments ?? [] { scheduleSemanticTokens(doc) }
            }
        case "window/showMessage":
            if let m = params["message"].string { lastMessage = m }
        default:
            break
        }
    }

    private func issue(from d: JSON, url: URL) -> Issue? {
        let sev = d["severity"].int ?? 1
        guard sev <= 2 || (sev == 3 && AppSettings.shared.showLiveIssues) else { return nil }
        let severity: Issue.Severity = sev == 1 ? .error : sev == 2 ? .warning : .note
        var issue = Issue(severity: severity, message: d["message"].string ?? "", fileURL: url, source: .live)
        issue.line = d["range"]["start"]["line"].int ?? 0
        issue.column = d["range"]["start"]["character"].int ?? 0
        issue.endLine = d["range"]["end"]["line"].int ?? issue.line
        issue.endColumn = d["range"]["end"]["character"].int ?? issue.column
        issue.code = d["code"].string ?? d["code"].int.map(String.init)
        issue.rendered = d["data"]["rendered"].string
        for rel in d["relatedInformation"].array ?? [] {
            if let m = rel["message"].string { issue.notes.append(m) }
        }
        return issue
    }

    // MARK: Document sync

    func didOpen(_ doc: EditorDocument) {
        guard let client, state != .starting, doc.language == .rust || doc.url.lastPathComponent == "Cargo.toml" else { return }
        guard opened[doc.url] == nil, doc.loadError == nil else { return }
        opened[doc.url] = doc.version
        client.notify("textDocument/didOpen", ["textDocument": [
            "uri": .string(doc.url.absoluteString), "languageId": .string(doc.language == .rust ? "rust" : "toml"),
            "version": .int(doc.version), "text": .string(doc.text),
        ]])
        if changedSinceCheck.contains(doc.url.canonical) { filesChangedOutside() }
        scheduleSemanticTokens(doc)
    }

    func didChange(_ doc: EditorDocument) {
        guard opened[doc.url] != nil else { return }
        pendingChanges.insert(doc.url)
        changeDebouncer.schedule { [weak self] in self?.flushChanges() }
    }

    func flushChanges() {
        guard let client, let ws = workspace else { pendingChanges.removeAll(); return }
        for url in pendingChanges {
            guard let doc = ws.documents[url], opened[url] != nil else { continue }
            opened[url] = doc.version
            client.notify("textDocument/didChange", [
                "textDocument": ["uri": .string(url.absoluteString), "version": .int(doc.version)],
                "contentChanges": [["text": .string(doc.text)]],
            ])
            scheduleSemanticTokens(doc)
        }
        pendingChanges.removeAll()
    }

    func didSave(_ doc: EditorDocument) {
        guard let client, opened[doc.url] != nil else { return }
        flushChanges()
        expectCheck()
        client.notify("textDocument/didSave", ["textDocument": ["uri": .string(doc.url.absoluteString)]])
    }

    /// Another program changed files. rust-analyzer only checks again after a save, so ask it to:
    /// until then, the compiler's warnings and fixes have positions from before the change.
    func filesChangedOutside() {
        guard let client, state != .starting else { return }
        flushChanges()
        expectCheck()
        client.notify("rust-analyzer/runFlycheck", ["textDocument": .null])
    }

    private func expectCheck() {
        checksAreCurrent = false
        isAwaitingCheck = true
    }

    func didClose(_ doc: EditorDocument) {
        guard let client, opened.removeValue(forKey: doc.url) != nil else { return }
        client.notify("textDocument/didClose", ["textDocument": ["uri": .string(doc.url.absoluteString)]])
    }

    func didChangeWatchedFiles(_ urls: [URL]) {
        guard let client, state != .starting else { return }
        let changes: [JSON] = urls.map { ["uri": .string($0.absoluteString), "type": .int(FileManager.default.fileExists(atPath: $0.path) ? 2 : 3)] }
        client.notify("workspace/didChangeWatchedFiles", ["changes": .array(changes)])
        // Checking for each change could go on forever: a check runs build.rs, which may write to
        // src. A file's positions only matter once it's open, so check when it's opened.
        changedSinceCheck.formUnion(urls.filter { $0.pathExtension == "rs" }.map(\.canonical))
    }

    private func textDocumentPosition(_ doc: EditorDocument, _ offset: Int) -> JSON {
        ["textDocument": ["uri": .string(doc.url.absoluteString)], "position": doc.lspPosition(offset)]
    }

    private var canRequest: Bool { client != nil && state != .starting && !(state.isUnavailable) }

    // MARK: Requests

    func completion(_ doc: EditorDocument, offset: Int, trigger: String?) async -> CompletionResult? {
        guard let client, canRequest, opened[doc.url] != nil else { return nil }
        flushChanges()
        if let previous = completionRequestID { client.cancel(previous) }
        var params = textDocumentPosition(doc, offset)
        if let trigger { params = merge(params, ["context": ["triggerKind": 2, "triggerCharacter": .string(trigger)]]) }
        else { params = merge(params, ["context": ["triggerKind": 1]]) }
        guard let result = try? await client.request("textDocument/completion", params, idHandler: { [weak self] in self?.completionRequestID = $0 }) else { return nil }
        let itemsJSON = result.array ?? result["items"].array ?? []
        let incomplete = result["isIncomplete"].bool ?? false
        var items: [CompletionItem] = []
        items.reserveCapacity(itemsJSON.count)
        for (i, it) in itemsJSON.enumerated() {
            let label = it["label"].string ?? ""
            var editRange: NSRange? = nil
            var insert = it["insertText"].string ?? label
            if !it["textEdit"].isNull {
                let te = it["textEdit"]
                let range = te["range"].isNull ? te["replace"] : te["range"]
                editRange = doc.range(lsp: range)
                insert = te["newText"].string ?? insert
            }
            let additional = (it["additionalTextEdits"].array ?? []).compactMap { lspEdit($0, url: doc.url) }
            items.append(CompletionItem(
                id: i, label: label, kind: it["kind"].int ?? 1, detail: it["detail"].string,
                labelDetail: it["labelDetails"]["detail"].string, documentation: markup(it["documentation"]),
                sortText: it["sortText"].string ?? label, filterText: it["filterText"].string ?? label,
                insertText: insert, isSnippet: it["insertTextFormat"].int == 2, editRange: editRange,
                additionalEdits: additional, deprecated: it["deprecated"].bool ?? false, raw: it))
        }
        return CompletionResult(items: items, isIncomplete: incomplete)
    }

    func resolve(_ item: CompletionItem, in doc: EditorDocument) async -> CompletionItem {
        guard let client, canRequest else { return item }
        guard let result = try? await client.request("completionItem/resolve", item.raw) else { return item }
        var updated = item
        updated.documentation = markup(result["documentation"]) ?? item.documentation
        updated.detail = result["detail"].string ?? item.detail
        let additional = (result["additionalTextEdits"].array ?? []).compactMap { lspEdit($0, url: doc.url) }
        if !additional.isEmpty { updated.additionalEdits = additional }
        return updated
    }

    func hover(_ doc: EditorDocument, offset: Int) async -> String? {
        guard let client, canRequest, opened[doc.url] != nil else { return nil }
        flushChanges()
        guard let result = try? await client.request("textDocument/hover", textDocumentPosition(doc, offset)) else { return nil }
        return markup(result["contents"])
    }

    func definition(_ doc: EditorDocument, offset: Int) async -> [LSPLocation] {
        guard let client, canRequest, opened[doc.url] != nil else { return [] }
        flushChanges()
        guard let result = try? await client.request("textDocument/definition", textDocumentPosition(doc, offset)) else { return [] }
        let list = result.array ?? (result.isNull ? [] : [result])
        return list.compactMap { loc in
            let uri = loc["uri"].string ?? loc["targetUri"].string
            let range = loc["range"].isNull ? loc["targetSelectionRange"] : loc["range"]
            guard let uri, let url = URL(string: uri) else { return nil }
            return LSPLocation(url: url.canonical, range: range)
        }
    }

    func references(_ doc: EditorDocument, offset: Int) async -> [LSPLocation] {
        guard let client, canRequest else { return [] }
        flushChanges()
        var params = textDocumentPosition(doc, offset)
        params = merge(params, ["context": ["includeDeclaration": true]])
        guard let result = try? await client.request("textDocument/references", params) else { return [] }
        return (result.array ?? []).compactMap { loc in
            guard let uri = loc["uri"].string, let url = URL(string: uri) else { return nil }
            return LSPLocation(url: url.canonical, range: loc["range"])
        }
    }

    /// Occurrences of the symbol at `offset` in this document (for Edit All in Scope).
    func documentHighlights(_ doc: EditorDocument, offset: Int) async -> [NSRange] {
        guard let client, canRequest, opened[doc.url] != nil else { return [] }
        flushChanges()
        guard let result = try? await client.request("textDocument/documentHighlight", textDocumentPosition(doc, offset)) else { return [] }
        return (result.array ?? []).map { doc.range(lsp: $0["range"]) }.sorted { $0.location < $1.location }
    }

    func formatting(_ doc: EditorDocument) async -> [TextEdit]? {
        guard let client, canRequest, opened[doc.url] != nil else { return nil }
        flushChanges()
        let params: JSON = ["textDocument": ["uri": .string(doc.url.absoluteString)],
                            "options": ["tabSize": .int(AppSettings.shared.tabWidth), "insertSpaces": .bool(AppSettings.shared.useSpaces)]]
        guard let result = try? await client.request("textDocument/formatting", params) else { return nil }
        return (result.array ?? []).compactMap { lspEdit($0, url: doc.url) }
    }

    func rename(_ doc: EditorDocument, offset: Int, newName: String) async -> JSON? {
        guard let client, canRequest else { return nil }
        flushChanges()
        let params = merge(textDocumentPosition(doc, offset), ["newName": .string(newName)])
        return try? await client.request("textDocument/rename", params)
    }

    func prepareRename(_ doc: EditorDocument, offset: Int) async -> (NSRange, String)? {
        guard let client, canRequest else { return nil }
        flushChanges()
        guard let result = try? await client.request("textDocument/prepareRename", textDocumentPosition(doc, offset)), !result.isNull else { return nil }
        let rangeJSON = result["range"].isNull ? result : result["range"]
        let r = doc.range(lsp: rangeJSON)
        let placeholder = result["placeholder"].string ?? doc.nsText.substring(with: r)
        return (r, placeholder)
    }

    func codeActions(_ doc: EditorDocument, range: NSRange) async -> [JSON] {
        guard let client, canRequest, opened[doc.url] != nil else { return [] }
        flushChanges()
        let version = doc.version
        func request(_ start: JSON, _ end: JSON) async -> [JSON] {
            let params: JSON = ["textDocument": ["uri": .string(doc.url.absoluteString)], "range": ["start": start, "end": end],
                                "context": ["diagnostics": [], "triggerKind": 1]]
            return (try? await client.request("textDocument/codeAction", params))?.array ?? []
        }
        var actions = await request(doc.lspPosition(range.location), doc.lspPosition(NSMaxRange(range)))
        guard doc.version == version else { return [] }
        // rust-analyzer's own actions are computed for the current text. The compiler's are
        // ready-made edits to the file as it was checked: ask for them at their old position and
        // move them, or leave them out if that code has changed. Both can come with their edit,
        // but only the compiler's say whether they're preferred (from rustc's applicability).
        func isFromCompiler(_ action: JSON) -> Bool { !action["isPreferred"].isNull && action["data"].isNull }
        let current = doc.lspPosition(range.location)["line"].int ?? 0
        let saved = doc.linesBeforeEdits.nearest(current)
        if saved != current {
            actions.removeAll(where: isFromCompiler)
            actions += await request(["line": .int(saved), "character": 0], ["line": .int(saved + 1), "character": 0]).filter(isFromCompiler)
        }
        guard doc.version == version else { return [] }
        let usable = checksAreCurrent && !doc.hasChangedOnDisk
        let map = doc.linesSinceSave
        return actions.compactMap { action in
            guard isFromCompiler(action) else { return action }
            return usable ? moveCompilerFix(action, in: doc, map: map) : nil
        }
    }

    /// The compiler's fix as an edit of the current text; nil if it no longer fits.
    private func moveCompilerFix(_ action: JSON, in doc: EditorDocument, map: LineMap) -> JSON? {
        var edits: [TextEdit] = []
        func add(_ uri: String?, _ list: [JSON]?) -> Bool {
            guard let uri, let url = URL(string: uri)?.canonical, url == doc.url, let list else { return false }
            for item in list {
                guard let edit = lspEdit(item, url: url), let moved = map.move(edit) else { return false }
                edits.append(moved)
            }
            return true
        }
        for (uri, list) in action["edit"]["changes"].object ?? [:] where !add(uri, list.array) { return nil }
        for change in action["edit"]["documentChanges"].array ?? [] {
            guard add(change["textDocument"]["uri"].string, change["edits"].array) else { return nil }
        }
        guard !edits.isEmpty else { return nil }
        let list: [JSON] = edits.map { e in
            ["range": ["start": ["line": .int(e.startLine), "character": .int(e.startColumn)],
                       "end": ["line": .int(e.endLine), "character": .int(e.endColumn)]],
             "newText": .string(e.newText)]
        }
        return merge(action, ["edit": ["changes": .object([doc.url.absoluteString: .array(list)])]])
    }

    func resolveCodeAction(_ action: JSON) async -> JSON {
        guard let client, action["edit"].isNull, !action["data"].isNull else { return action }
        return (try? await client.request("codeAction/resolve", action)) ?? action
    }

    func workspaceSymbols(_ query: String) async -> [(String, Int, LSPLocation, String?)] {
        guard let client, canRequest else { return [] }
        guard let result = try? await client.request("workspace/symbol", ["query": .string(query)]) else { return [] }
        return (result.array ?? []).compactMap { s in
            guard let name = s["name"].string, let uri = s["location"]["uri"].string, let url = URL(string: uri) else { return nil }
            return (name, s["kind"].int ?? 0, LSPLocation(url: url.canonical, range: s["location"]["range"]), s["containerName"].string)
        }
    }

    // MARK: Semantic tokens

    func scheduleSemanticTokens(_ doc: EditorDocument) {
        guard doc.language == .rust else { return }
        semanticDebouncer.schedule { [weak self, weak doc] in
            guard let self, let doc else { return }
            Task { await self.requestSemanticTokens(doc) }
        }
    }

    private func requestSemanticTokens(_ doc: EditorDocument) async {
        guard let client, canRequest, opened[doc.url] != nil, !tokenTypes.isEmpty else { return }
        flushChanges()
        let version = doc.version
        guard let result = try? await client.request("textDocument/semanticTokens/full", ["textDocument": ["uri": .string(doc.url.absoluteString)]]),
              let data = result["data"].array, doc.version == version else { return }
        var tokens: [SemanticToken] = []
        tokens.reserveCapacity(data.count / 5)
        var line = 0, char = 0
        var k = 0
        let ints = data.map { $0.int ?? 0 }
        while k + 4 < ints.count {
            let dl = ints[k], ds = ints[k + 1], len = ints[k + 2], type = ints[k + 3], mods = ints[k + 4]
            if dl > 0 { line += dl; char = ds } else { char += ds }
            k += 5
            guard type < tokenTypes.count else { continue }
            var modSet = Set<String>()
            var bit = 0
            var m = mods
            while m > 0 {
                if m & 1 == 1, bit < tokenModifiers.count { modSet.insert(tokenModifiers[bit]) }
                m >>= 1; bit += 1
            }
            guard let kind = Self.mapSemantic(type: tokenTypes[type], modifiers: modSet) else { continue }
            let start = doc.lineIndex.lineStart(line) + char
            tokens.append(SemanticToken(start: start, length: len, kind: kind))
        }
        doc.highlighter.setSemanticTokens(tokens, storage: doc.storage)
    }

    static func mapSemantic(type: String, modifiers: Set<String>) -> TokenKind? {
        let isDecl = modifiers.contains("declaration") || modifiers.contains("definition")
        let isLib = modifiers.contains("library") || modifiers.contains("defaultLibrary")
        switch type {
        case "struct", "enum", "union", "typeAlias", "interface", "class", "type":
            return isDecl ? .typeDeclaration : (isLib ? .otherType : .projectType)
        case "typeParameter": return isDecl ? .typeDeclaration : .projectType
        case "builtinType": return .otherType
        case "selfTypeKeyword", "selfKeyword", "keyword", "boolean": return .keyword
        case "function", "method": return isDecl ? .otherDeclaration : (isLib ? .otherFunction : .projectFunction)
        case "macro": return isDecl ? .otherDeclaration : .macro
        case "enumMember": return isDecl ? .otherDeclaration : (isLib ? .otherConstant : .projectConstant)
        case "const", "static": return isDecl ? .otherDeclaration : (isLib ? .otherConstant : .projectConstant)
        case "property": return isDecl ? .otherDeclaration : (isLib ? .otherVariable : .projectVariable)
        case "variable": return isDecl ? .otherDeclaration : .identifier
        case "parameter", "namespace", "label": return type == "label" ? .lifetime : .identifier
        case "lifetime": return .lifetime
        case "attribute", "builtinAttribute", "derive", "decorator", "deriveHelper", "toolModule": return .attribute
        default: return nil
        }
    }

    // MARK: Helpers

    func lspEdit(_ e: JSON, url: URL) -> TextEdit? {
        guard let newText = e["newText"].string else { return nil }
        let r = e["range"]
        return TextEdit(fileURL: url, startLine: r["start"]["line"].int ?? 0, startColumn: r["start"]["character"].int ?? 0,
                        endLine: r["end"]["line"].int ?? 0, endColumn: r["end"]["character"].int ?? 0, newText: newText)
    }

    private func markup(_ value: JSON) -> String? {
        switch value {
        case .string(let s): return s
        case .object:
            if let v = value["value"].string {
                if let lang = value["language"].string { return "```\(lang)\n\(v)\n```" }
                return v
            }
            return nil
        case .array(let a):
            let parts = a.compactMap { markup($0) }
            return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
        default: return nil
        }
    }

    private func merge(_ a: JSON, _ b: JSON) -> JSON {
        guard case .object(var x) = a, case .object(let y) = b else { return a }
        for (k, v) in y { x[k] = v }
        return .object(x)
    }
}

extension LanguageService.State {
    var isUnavailable: Bool { if case .unavailable = self { return true }; return false }
}

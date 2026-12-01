import Foundation
import SwiftUI

struct DebugFrame: Identifiable, Hashable {
    var id: Int
    var name: String
    var url: URL?
    var line: Int        // 0-based
    var column: Int
    var module: String?
    var isUserCode: Bool { url != nil }
}

struct DebugThread: Identifiable, Hashable {
    var id: Int
    var name: String
    var frames: [DebugFrame] = []
}

/// What the Variables view lists.
enum VariablesFilter: String, CaseIterable, Identifiable {
    case auto = "Auto", local = "Local Variables", all = "All Variables"
    var id: Self { self }

    /// `nearbyCode` is the current line and the one before it, which decide what Auto shows.
    func apply(to variables: [DebugVariable], nearbyCode: String) -> [DebugVariable] {
        switch self {
        case .all: return variables
        case .local: return variables.filter { !$0.isGroup }
        case .auto:
            let locals = variables.filter { !$0.isGroup }
            let words = Set(nearbyCode.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init))
            // LLDB shows shadowed variables as "name @ file.rs:5".
            let used = locals.filter { v in words.contains(v.name.components(separatedBy: " @ ")[0]) }
            return used.isEmpty ? locals : used
        }
    }
}

struct DebugVariable: Identifiable, Hashable {
    var id: String { "\(parentRef):\(name)" }
    var parentRef: Int
    var name: String
    var value: String
    var type: String?
    var reference: Int
    /// A whole scope (globals, registers) rather than one variable.
    var isGroup = false
    var hasChildren: Bool { reference > 0 }
}

/// LLDB debugging over the Debug Adapter Protocol (lldb-dap from Xcode's toolchain).
@MainActor
@Observable
final class DebuggerModel {
    enum State: Equatable { case idle, launching, running, stopped, terminated }

    var state: State = .idle
    var threads: [DebugThread] = []
    var stoppedThreadID: Int?
    var selectedFrame: DebugFrame?
    var variables: [DebugVariable] = []
    var children: [Int: [DebugVariable]] = [:]
    var stopDescription = ""
    var processID: Int?
    var stopOnPanic = true
    /// Xcode-style watch expressions, re-evaluated whenever the program stops.
    var watches: [String] = [] { didSet { persistWatches() } }
    var watchResults: [String: DebugVariable] = [:]
    /// The program's terminal while debugging (stdin/stdout/stderr).
    @ObservationIgnored private(set) var terminal: DebugTerminal?
    @ObservationIgnored weak var workspace: Workspace?
    @ObservationIgnored private var transport: JSONRPCTransport?
    @ObservationIgnored private var seq = 1
    @ObservationIgnored private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    @ObservationIgnored private var onExit: ((Int32) -> Void)?
    @ObservationIgnored private var exitCode: Int32 = 0
    @ObservationIgnored private var configured = false
    @ObservationIgnored private var sentBreakpointFiles: Set<URL> = []
    @ObservationIgnored static var cachedSysroot: String?

    @ObservationIgnored private var processStarted = false

    var isActive: Bool { state != .idle && state != .terminated }

    static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
    var isStopped: Bool { state == .stopped }

    var isAvailable: Bool { Self.dapPath != nil }

    static var dapPath: String? { resolvedDAPPath }

    /// Located once, lazily and thread-safely (static lets are initialized atomically).
    nonisolated static let resolvedDAPPath: String? = {
        for candidate in ["/Applications/Xcode.app/Contents/Developer/usr/bin/lldb-dap",
                          "/Library/Developer/CommandLineTools/usr/bin/lldb-dap"]
        where FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        if let found = ShellEnvironment.which("lldb-dap") { return found }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["--find", "lldb-dap"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return p.terminationStatus == 0 && !out.isEmpty ? out : nil
    }()

    // MARK: Launch

    func launch(executable: String, arguments: [String], environment: [String: String], cwd: URL, onExit: @escaping (Int32) -> Void) {
        guard let dap = Self.dapPath, let ws = workspace else { return }
        if let previous = transport {
            // End the previous session now, so nothing from it leaks into this one.
            previous.send(["seq": .int(seq), "type": "request", "command": "disconnect", "arguments": ["terminateDebuggee": true]])
            seq += 1
            sessionEnded()
        }
        self.onExit = onExit
        exitCode = 0
        configured = false
        sentBreakpointFiles = []
        threads = []
        variables = []
        children = [:]
        selectedFrame = nil
        state = .launching
        processStarted = false
        let transport = JSONRPCTransport()
        transport.onMessage = { [weak self] msg in self?.handle(msg) }
        transport.onExit = { [weak self, weak transport] _ in
            // A previous session's adapter exiting late must not end this one.
            if let self, self.transport === transport { self.sessionEnded() }
        }
        transport.onStderr = { [weak ws] text in ws?.console.append(text, kind: .system) }
        do {
            // Like Xcode's (lldb) console, console input and "Debugger Command" actions are LLDB
            // commands; watches and log-message interpolation use the "watch" context instead.
            try transport.start(executable: dap, arguments: ["--repl-mode", "command"], directory: cwd)
        } catch {
            ws.console.appendLine("Could not start lldb-dap: \(error.localizedDescription)", kind: .error)
            state = .idle
            onExit(-1)
            return
        }
        self.transport = transport
        ws.console.debuggerCommandHandler = { [weak self] cmd in self?.evaluateREPL(cmd) }
        // The program runs in our pseudo terminal so the console can feed it stdin.
        var stream = UTF8Stream()
        let terminal = DebugTerminal { [weak ws] data in ws?.console.append(stream.decode(data), kind: .stdout) }
        self.terminal = terminal
        ws.console.inputHandler = { [weak terminal] text in terminal?.write(text) }
        ws.console.eofHandler = { [weak terminal] in terminal?.sendEOF() }

        Task {
            let sysroot = await Self.rustSysroot()
            do {
                _ = try await request("initialize", [
                    "clientID": "rustxcode", "clientName": "RustXcode", "adapterID": "lldb-dap",
                    "linesStartAt1": true, "columnsStartAt1": true, "pathFormat": "path",
                    "supportsVariableType": true, "supportsRunInTerminalRequest": false,
                ])
                var initCommands: [JSON] = []
                if let sysroot {
                    let etc = "\(sysroot)/lib/rustlib/etc"
                    if FileManager.default.fileExists(atPath: "\(etc)/lldb_lookup.py") {
                        initCommands.append(.string("command script import \"\(etc)/lldb_lookup.py\""))
                        initCommands.append(.string("command source -s 0 \"\(etc)/lldb_commands\""))
                    }
                }
                let env: [JSON] = environment.map { .string("\($0.key)=\($0.value)") }
                let launchTask = Task { try await self.request("launch", [
                    "program": .string(executable),
                    "args": .array(arguments.map { .string($0) }),
                    "cwd": .string(cwd.path),
                    "env": .array(env),
                    "stopOnEntry": false,
                    "initCommands": .array(initCommands),
                    "preRunCommands": .array((terminal?.lldbSettings ?? []).map { .string($0) }),
                ]) }
                _ = try await launchTask.value
                if !configured { await configure() }
            } catch {
                ws.console.appendLine("Debugger launch failed: \(error)", kind: .error)
                let security = await ProcessRunner.capture("/usr/sbin/DevToolsSecurity", ["-status"], in: cwd, timeout: 5)
                if security.stdout.contains("disabled") {
                    ws.console.appendLine("If macOS asked for “Developer Tools Access”, approve it and run again, or run `sudo DevToolsSecurity -enable` once.", kind: .system)
                }
                stop()
            }
        }
    }

    private func configure() async {
        guard !configured else { return }
        configured = true
        await sendAllBreakpoints()
        if stopOnPanic {
            _ = try? await request("setFunctionBreakpoints", ["breakpoints": [["name": "rust_panic"]]])
        }
        _ = try? await request("configurationDone", [:])
        if state == .launching { state = .running }
    }

    private static func rustSysroot() async -> String? {
        if let cachedSysroot { return cachedSysroot }
        guard let rustc = ShellEnvironment.which("rustc") else { return nil }
        let r = await ProcessRunner.capture(rustc, ["--print", "sysroot"], in: FileManager.default.homeDirectoryForCurrentUser)
        let s = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        cachedSysroot = s.isEmpty ? nil : s
        return cachedSysroot
    }

    // MARK: Transport

    private func request(_ command: String, _ arguments: JSON) async throws -> JSON {
        guard let transport else { throw LSPError(code: -1, message: "debugger not running") }
        let s = seq
        seq += 1
        return try await withCheckedThrowingContinuation { continuation in
            pending[s] = continuation
            transport.send(["seq": .int(s), "type": "request", "command": .string(command), "arguments": arguments])
        }
    }

    private func handle(_ msg: JSON) {
        switch msg["type"].string {
        case "response":
            guard let rs = msg["request_seq"].int, let c = pending.removeValue(forKey: rs) else { return }
            if msg["success"].bool == true { c.resume(returning: msg["body"]) }
            else {
                // lldb-dap puts the readable reason in body.error.format; `message` is often generic.
                let detail = msg["body"]["error"]["format"].string ?? msg["message"].string ?? "request failed"
                c.resume(throwing: LSPError(code: -1, message: detail))
            }
        case "event":
            handleEvent(msg["event"].string ?? "", msg["body"])
        case "request":
            // No reverse requests are used (see DebugTerminal for why not runInTerminal).
            transport?.send(["seq": .int(seq), "type": "response", "request_seq": msg["seq"], "success": false,
                             "command": msg["command"], "message": "unsupported"])
            seq += 1
        default: break
        }
    }

    private func handleEvent(_ event: String, _ body: JSON) {
        guard let ws = workspace else { return }
        switch event {
        case "initialized":
            Task { await configure() }
        case "output":
            let category = body["category"].string ?? "console"
            let text = body["output"].string ?? ""
            switch category {
            case "stdout": ws.console.append(text, kind: .stdout)
            case "stderr": ws.console.append(text, kind: .stderr)
            case "important": ws.console.append(text.hasSuffix("\n") ? text : text + "\n", kind: .system)
            default:
                // LLDB echoes every init command (Rust formatters) and reports the exit itself;
                // hide those like Xcode does ("Program ended with exit code" follows).
                if processStarted, !text.hasPrefix("(lldb) "), !Self.isExitReport(text) {
                    ws.console.append(text, kind: .debugger)
                }
            }
        case "process":
            processID = body["systemProcessId"].int
            processStarted = true
            ws.console.acceptsInput = terminal != nil
            if let pid = processID { ws.monitor.start(pid: Int32(pid)) }
            if state == .launching { state = .running }
        case "stopped":
            state = .stopped
            stoppedThreadID = body["threadId"].int
            let reason = body["reason"].string ?? ""
            var desc = body["description"].string ?? reason
            if reason == "function breakpoint" || desc.contains("rust_panic") { desc = "panic" }
            stopDescription = desc
            Task { await refreshStoppedState() }
            NSApp.activate(ignoringOtherApps: true)
        case "continued":
            state = .running
            ws.console.removeTrailingPrompt()
            selectedFrame = nil
            variables = []
            children = [:]
            ws.console.acceptsInput = terminal != nil
            ws.refreshAllDecorations()
        case "exited":
            exitCode = Int32(body["exitCode"].int ?? 0)
        case "terminated":
            sessionEnded()
        default:
            break
        }
    }

    private func sessionEnded() {
        guard state != .idle else { return }
        let code = exitCode
        state = .idle
        threads = []
        selectedFrame = nil
        variables = []
        children = [:]
        for (_, c) in pending { c.resume(throwing: LSPError(code: -1, message: "session ended")) }
        pending.removeAll()
        transport?.terminate()
        transport = nil
        workspace?.console.debuggerCommandHandler = nil
        workspace?.console.acceptsInput = false
        workspace?.console.inputHandler = nil
        workspace?.monitor.stop()
        watchResults = [:]
        workspace?.refreshAllDecorations()
        let cb = onExit
        onExit = nil
        let finish: @MainActor () -> Void = { [weak self] in
            self?.workspace?.console.appendLine("Program ended with exit code: \(code)")
            cb?(code)
        }
        // Print the program's last output before the exit message.
        if let terminal {
            self.terminal = nil
            terminal.close(completion: finish)
        } else {
            finish()
        }
    }

    // MARK: Stopped state

    private func refreshStoppedState() async {
        guard let threadsBody = try? await request("threads", [:]) else { return }
        var list: [DebugThread] = (threadsBody["threads"].array ?? []).map {
            DebugThread(id: $0["id"].int ?? 0, name: $0["name"].string ?? "Thread")
        }
        for i in list.indices {
            guard let st = try? await request("stackTrace", ["threadId": .int(list[i].id), "startFrame": 0, "levels": 60]) else { continue }
            list[i].frames = (st["stackFrames"].array ?? []).map { f in
                let path = f["source"]["path"].string
                let url = path.flatMap { p -> URL? in
                    FileManager.default.fileExists(atPath: p) ? URL(fileURLWithPath: p).canonical : nil
                }
                return DebugFrame(id: f["id"].int ?? 0, name: f["name"].string ?? "??", url: url,
                                  line: max(0, (f["line"].int ?? 1) - 1), column: max(0, (f["column"].int ?? 1) - 1),
                                  module: f["moduleId"].string)
            }
        }
        threads = list
        let stopped = list.first { $0.id == stoppedThreadID } ?? list.first
        // Prefer the first frame inside the project, like Xcode skipping into user code.
        let root = workspace?.rootURL.path ?? "/"
        let frame = stopped?.frames.first { $0.url?.path.hasPrefix(root) == true } ?? stopped?.frames.first { $0.url != nil } ?? stopped?.frames.first
        if let frame { await select(frame) }
        workspace?.showNavigator(.debug)
        withAnimation { workspace?.showDebugArea = true }
        // While paused the console talks to LLDB, like Xcode's (lldb) prompt.
        workspace?.console.acceptsInput = false
        if await runBreakpointActions(at: frame) { return }
        workspace?.console.showPrompt()
    }

    /// Run Xcode-style breakpoint actions that lldb-dap can't do itself (debugger commands,
    /// or log messages without auto-continue). Returns true if execution was continued.
    private func runBreakpointActions(at frame: DebugFrame?) async -> Bool {
        guard let frame, let url = frame.url, let ws = workspace,
              let bp = ws.breakpoint(url: url, line: frame.line), !bp.actions.isEmpty, !bp.isLogpoint else { return false }
        for action in bp.actions {
            switch action.kind {
            case .log:
                ws.console.append(await interpolate(action.text, frameID: frame.id) + "\n", kind: .debugger)
            case .debuggerCommand:
                do {
                    let r = try await request("evaluate", ["expression": .string(action.text), "context": "repl", "frameId": .int(frame.id)])
                    if let out = r["result"].string, !out.isEmpty {
                        ws.console.append(out.hasSuffix("\n") ? out : out + "\n", kind: .debugger)
                    }
                } catch {
                    ws.console.append("error: \(action.text): \(error)\n", kind: .error)
                }
            }
        }
        if bp.autoContinue {
            continueExecution()
            return true
        }
        return false
    }

    /// Expand `{expression}` (and Xcode's `@expression@`) in a log message.
    func interpolate(_ template: String, frameID: Int?) async -> String {
        var result = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(where: { $0 == "{" || $0 == "@" }) {
            let closer: Character = rest[open] == "{" ? "}" : "@"
            result += rest[..<open]
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: closer) else { result += rest[open...]; rest = ""; break }
            let expr = String(rest[afterOpen..<close])
            var args: [String: JSON] = ["expression": .string(expr), "context": "watch"]
            if let frameID { args["frameId"] = .int(frameID) }
            let value = (try? await request("evaluate", .object(args)))?["result"].string ?? "<error>"
            result += value
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }

    // MARK: Watch expressions

    func addWatch(_ expression: String) {
        let e = expression.trimmingCharacters(in: .whitespaces)
        guard !e.isEmpty, !watches.contains(e) else { return }
        watches.append(e)
        Task { await evaluateWatches() }
    }

    func removeWatch(_ expression: String) {
        watches.removeAll { $0 == expression }
        watchResults.removeValue(forKey: expression)
    }

    func evaluateWatches() async {
        guard state == .stopped else { return }
        var results: [String: DebugVariable] = [:]
        for expr in watches {
            var args: [String: JSON] = ["expression": .string(expr), "context": "watch"]
            if let f = selectedFrame { args["frameId"] = .int(f.id) }
            do {
                let r = try await request("evaluate", .object(args))
                results[expr] = DebugVariable(parentRef: -1, name: expr, value: r["result"].string ?? "", type: r["type"].string,
                                              reference: r["variablesReference"].int ?? 0)
            } catch {
                results[expr] = DebugVariable(parentRef: -1, name: expr, value: "error: \(error)", type: nil, reference: 0)
            }
        }
        watchResults = results
    }

    func loadWatches() {
        guard let root = workspace?.rootURL else { return }
        watches = ProjectStateStore.load([String].self, root: root, name: "watches") ?? []
    }

    private func persistWatches() {
        guard let root = workspace?.rootURL else { return }
        ProjectStateStore.save(watches, root: root, name: "watches")
    }

    func select(_ frame: DebugFrame) async {
        selectedFrame = frame
        children = [:]
        if let url = frame.url, let ws = workspace {
            ws.openFile(url, permanent: true, line: frame.line, column: frame.column)
            ws.refreshAllDecorations()
        }
        Task { await evaluateWatches() }
        guard let scopes = try? await request("scopes", ["frameId": .int(frame.id)]) else { variables = []; return }
        var vars: [DebugVariable] = []
        for scope in scopes["scopes"].array ?? [] {
            let name = scope["name"].string ?? ""
            guard let ref = scope["variablesReference"].int, ref > 0 else { continue }
            if ["register", "global", "static"].contains(where: name.lowercased().contains) {
                vars.append(DebugVariable(parentRef: 0, name: name, value: "", type: nil, reference: ref, isGroup: true))
                continue
            }
            vars += await fetchVariables(ref)
        }
        variables = vars
    }

    func fetchVariables(_ ref: Int) async -> [DebugVariable] {
        guard let body = try? await request("variables", ["variablesReference": .int(ref)]) else { return [] }
        return (body["variables"].array ?? []).map {
            DebugVariable(parentRef: ref, name: $0["name"].string ?? "", value: $0["value"].string ?? "",
                          type: $0["type"].string, reference: $0["variablesReference"].int ?? 0)
        }
    }

    func loadChildren(_ variable: DebugVariable) {
        guard variable.reference > 0, children[variable.reference] == nil else { return }
        Task { children[variable.reference] = await fetchVariables(variable.reference) }
    }

    /// The selected frame's line and the one before it.
    var nearbyCode: String {
        guard let frame = selectedFrame, let url = frame.url,
              let text = workspace?.documents[url]?.text ?? (try? String(contentsOf: url, encoding: .utf8)) else { return "" }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.indices.contains(frame.line) else { return "" }
        return lines[max(0, frame.line - 1)...frame.line].joined(separator: "\n")
    }

    func currentLine(for url: URL) -> (line: Int, message: String)? {
        guard state == .stopped, let f = selectedFrame, f.url == url else { return nil }
        let idx = (threads.firstIndex { $0.id == stoppedThreadID } ?? 0) + 1
        return (f.line, "Thread \(idx): \(stopDescription)")
    }

    // MARK: Controls

    private var threadArg: JSON { ["threadId": .int(stoppedThreadID ?? threads.first?.id ?? 0)] }

    func continueExecution() {
        guard state == .stopped else { return }
        workspace?.console.removeTrailingPrompt()
        Task { _ = try? await request("continue", threadArg) }
    }

    func pause() {
        guard state == .running else { return }
        Task { _ = try? await request("pause", threadArg) }
    }

    func stepOver() { step("next") }
    func stepInto() { step("stepIn") }
    func stepOut() { step("stepOut") }

    private func step(_ command: String) {
        guard state == .stopped else { return }
        state = .running
        workspace?.console.removeTrailingPrompt()
        Task { _ = try? await request(command, threadArg) }
    }

    func stop() {
        guard let current = transport else { return }
        Task {
            _ = try? await request("disconnect", ["terminateDebuggee": true])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                // Only end the session that was stopped, not one launched since.
                if let self, self.transport === current { self.sessionEnded() }
            }
        }
    }

    func evaluateREPL(_ expression: String) {
        let expr = expression.trimmingCharacters(in: .whitespaces)
        guard !expr.isEmpty, transport != nil else { return }
        Task {
            var args: JSON = ["expression": .string(expr), "context": "repl"]
            if let f = selectedFrame { args = ["expression": .string(expr), "context": "repl", "frameId": .int(f.id)] }
            do {
                let r = try await request("evaluate", args)
                if let result = r["result"].string, !result.isEmpty {
                    workspace?.console.append(result.hasSuffix("\n") ? result : result + "\n", kind: .debugger)
                }
                if state == .stopped { workspace?.console.showPrompt() }
            } catch {
                workspace?.console.append("error: \(error)\n", kind: .error)
            }
        }
    }

    // MARK: Breakpoints

    /// DAP `SourceBreakpoint` for a breakpoint (condition, ignore count, logpoint message).
    /// LLDB's own "Process 123 exited with status = 0 (0x00000000)" line.
    static func isExitReport(_ text: String) -> Bool {
        text.range(of: #"^Process \d+ exited with status = "#, options: .regularExpression) != nil
    }

    static func dapBreakpoint(_ bp: Breakpoint) -> JSON {
        var b: [String: JSON] = ["line": .int(bp.line + 1)]
        if !bp.condition.isEmpty { b["condition"] = .string(bp.condition) }
        // lldb-dap stops on the Nth hit for hitCondition "N"; Xcode's "ignore N times" = stop on N+1.
        if bp.ignoreCount > 0 { b["hitCondition"] = .string("\(bp.ignoreCount + 1)") }
        if bp.isLogpoint { b["logMessage"] = .string(bp.actions.map(\.text).joined(separator: "\n")) }
        return .object(b)
    }

    func syncBreakpoints() {
        guard transport != nil, configured else { return }
        Task { await sendAllBreakpoints() }
    }

    private func sendAllBreakpoints() async {
        guard let ws = workspace else { return }
        let active = ws.breakpointsActive
        let byFile = Dictionary(grouping: ws.breakpoints, by: \.fileURL)
        let files = Set(byFile.keys).union(sentBreakpointFiles)
        for url in files {
            let bps = active ? (byFile[url] ?? []).filter(\.isEnabled) : []
            let list: [JSON] = bps.map(Self.dapBreakpoint)
            // Debug info records the real path (/private/tmp/...), so resolve symlinks.
            _ = try? await request("setBreakpoints", ["source": ["path": .string(Self.realPath(url)), "name": .string(url.lastPathComponent)],
                                                       "breakpoints": .array(list), "sourceModified": false])
            if bps.isEmpty { sentBreakpointFiles.remove(url) } else { sentBreakpointFiles.insert(url) }
        }
    }
}

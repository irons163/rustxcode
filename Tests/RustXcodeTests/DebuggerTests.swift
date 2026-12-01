import XCTest
@testable import RustXcode

@MainActor
final class DebuggerTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-dbg-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testDAPBreakpointMapping() {
        var bp = Breakpoint(fileURL: URL(fileURLWithPath: "/tmp/a.rs"), line: 9)
        XCTAssertEqual(DebuggerModel.dapBreakpoint(bp), ["line": 10])
        bp.condition = "x > 3"
        bp.ignoreCount = 2
        XCTAssertEqual(DebuggerModel.dapBreakpoint(bp), ["line": 10, "condition": "x > 3", "hitCondition": "3"])
        // Log-only + auto-continue becomes a DAP logpoint.
        bp.actions = [BreakpointAction(kind: .log, text: "x = {x}")]
        bp.autoContinue = true
        XCTAssertEqual(DebuggerModel.dapBreakpoint(bp)["logMessage"], "x = {x}")
        // A debugger command keeps it a stopping breakpoint (actions run by the app).
        bp.actions.append(BreakpointAction(kind: .debuggerCommand, text: "bt"))
        XCTAssertTrue(DebuggerModel.dapBreakpoint(bp)["logMessage"].isNull)
    }

    func testConsolePromptIsShownOnceAndRemovedOnResume() {
        let console = ConsoleModel()
        console.append("output without newline", kind: .stdout)
        console.showPrompt()
        console.showPrompt()
        XCTAssertEqual(console.storage.string, "output without newline\n(lldb) ")
        console.removeTrailingPrompt()
        console.append("more output\n", kind: .stdout)
        XCTAssertEqual(console.storage.string, "output without newline\nmore output\n")
    }

    func testConsoleOutputFilterKeepsHiddenOutputAndPendingInput() {
        let console = ConsoleModel()
        console.append("from program", kind: .stdout)
        console.appendLine("Debugger launch failed", kind: .error)
        console.append("oops\n", kind: .stderr)
        console.showPrompt()
        let everything = "from program\nDebugger launch failed\noops\n(lldb) "
        XCTAssertEqual(console.storage.string, everything)
        console.storage.append(NSAttributedString(string: "typing"))

        console.output = .target
        XCTAssertEqual(console.storage.string, "from programoops\ntyping")
        console.removeTrailingPrompt()
        console.showPrompt()
        XCTAssertEqual(console.storage.string, "from programoops\ntyping")
        console.output = .debugger
        XCTAssertEqual(console.storage.string, "Debugger launch failed\n(lldb) typing")
        console.append("hidden while filtered\n", kind: .stdout)
        XCTAssertEqual(console.storage.string, "Debugger launch failed\n(lldb) typing")
        XCTAssertEqual(console.fullText, everything + "hidden while filtered\n")
        console.output = .all
        XCTAssertEqual(console.storage.string, everything + "hidden while filtered\ntyping")
        XCTAssertEqual(console.outputEnd, (console.fullText as NSString).length)

        console.clear()
        console.output = .target
        console.output = .all
        XCTAssertEqual(console.storage.string, "typing")
        XCTAssertEqual(console.fullText, "")
    }

    func testConsoleFilterSeparatesProgramInputFromDebuggerCommands() {
        let console = ConsoleModel()
        var commands: [String] = [], input: [String] = []
        console.debuggerCommandHandler = { commands.append($0) }
        console.inputHandler = { input.append($0) }
        console.storage.append(NSAttributedString(string: "bt"))
        console.submitInput()
        console.acceptsInput = true
        console.storage.append(NSAttributedString(string: "hello"))
        console.submitInput()
        XCTAssertEqual(commands, ["bt"])
        XCTAssertEqual(input, ["hello\n"])
        console.output = .target
        XCTAssertEqual(console.storage.string, "hello\n")
        console.output = .debugger
        XCTAssertEqual(console.storage.string, "bt\n")
    }

    func testConsoleTrimsHiddenOutputToo() {
        let console = ConsoleModel()
        console.output = .debugger
        for _ in 0..<5 { console.append(String(repeating: "x", count: 600_000), kind: .stdout) }
        XCTAssertEqual(console.storage.length, 0)
        XCTAssertLessThanOrEqual(console.fullText.utf16.count, 2_000_000)
        console.clear()
        console.append(String(repeating: "y", count: 2_500_000) + "end", kind: .stdout)
        XCTAssertEqual(console.fullText.utf16.count, 1_000_000)
        XCTAssertTrue(console.fullText.hasSuffix("end"))
    }

    func testVariablesFilter() {
        func variable(_ name: String, group: Bool = false) -> DebugVariable {
            DebugVariable(parentRef: 1, name: name, value: "", type: nil, reference: 0, isGroup: group)
        }
        let all = [variable("square"), variable("square_root"), variable("args @ main.rs:5"), variable("Globals", group: true), variable("Registers", group: true)]
        func names(_ filter: VariablesFilter, _ code: String = "") -> [String] { filter.apply(to: all, nearbyCode: code).map(\.name) }
        XCTAssertEqual(names(.all), all.map(\.name))
        XCTAssertEqual(names(.local), ["square", "square_root", "args @ main.rs:5"])
        XCTAssertEqual(names(.auto, "println!(\"area = {square}\");"), ["square"])
        XCTAssertEqual(names(.auto, "use_it(args)"), ["args @ main.rs:5"])
        // Nothing nearby is a variable: show the locals rather than an empty list.
        XCTAssertEqual(names(.auto, "}"), names(.local))
    }

    func testIconLabelsLeaveOutShortcuts() {
        XCTAssertEqual(iconLabel(from: "Step over (F6)"), "Step over")
        XCTAssertEqual(iconLabel(from: "Show in Finder"), "Show in Finder")
    }

    func testLLDBExitReportIsRecognized() {
        XCTAssertTrue(DebuggerModel.isExitReport("Process 61096 exited with status = 0 (0x00000000) \n"))
        XCTAssertFalse(DebuggerModel.isExitReport("total = 20"))
    }

    func testOldBreakpointsStillDecode() throws {
        let json = #"[{"id":"0A0A9EA5-0000-0000-0000-000000000000","fileURL":"file:///tmp/a.rs","line":3,"isEnabled":false,"condition":""}]"#
        let bps = try JSONDecoder().decode([Breakpoint].self, from: Data(json.utf8))
        XCTAssertEqual(bps.first?.line, 3)
        XCTAssertEqual(bps.first?.isEnabled, false)
        XCTAssertEqual(bps.first?.ignoreCount, 0)
        XCTAssertEqual(bps.first?.actions, [])
    }

    func testDebugTerminalCarriesProgramOutputAndInput() async throws {
        let ws = Workspace(root: tempDir)
        var stream = UTF8Stream()
        let terminal = try XCTUnwrap(DebugTerminal { data in ws.console.append(stream.decode(data), kind: .stdout) })
        XCTAssertTrue(terminal.path.hasPrefix("/dev/tty"), terminal.path)
        XCTAssertEqual(terminal.lldbSettings.first, "settings set target.input-path \(terminal.path)")
        // Open the terminal by path for stdin/stdout, as LLDB does for the debugged program.
        let tty = try XCTUnwrap(FileHandle(forUpdatingAtPath: terminal.path))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "echo started; [ -t 0 ] && echo isatty; read line; echo got:$line"]
        p.standardInput = tty
        p.standardOutput = tty
        p.standardError = tty
        try p.run()
        try tty.close()
        try await waitFor { ws.console.storage.string.contains("started") }
        XCTAssertTrue(ws.console.storage.string.contains("isatty"))
        terminal.write("hello\n")
        try await waitFor { ws.console.storage.string.contains("got:hello") }
        p.waitUntilExit()
        var closed = false
        terminal.close { closed = true }
        try await waitFor { closed }
    }

    func testProcessMonitorSamplesCurrentProcess() async throws {
        let sample = ProcessMonitor.sample(pid: getpid())
        XCTAssertNotNil(sample)
        XCTAssertGreaterThan(sample?.residentBytes ?? 0, 1_000_000)
        let monitor = ProcessMonitor()
        monitor.start(pid: getpid())
        XCTAssertTrue(monitor.isRunning)
        XCTAssertGreaterThan(monitor.memoryBytes, 0)
        monitor.stop()
        XCTAssertFalse(monitor.isRunning)
    }

    func testWatchExpressionsPersistPerProject() {
        let ws = Workspace(root: tempDir)
        ws.debugger.addWatch("points.len()")
        ws.debugger.addWatch("points.len()")
        XCTAssertEqual(ws.debugger.watches, ["points.len()"])
        let reopened = Workspace(root: tempDir)
        reopened.debugger.loadWatches()
        XCTAssertEqual(reopened.debugger.watches, ["points.len()"])
        reopened.debugger.removeWatch("points.len()")
        XCTAssertEqual(reopened.debugger.watches, [])
    }

    private func waitFor(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out"); return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}

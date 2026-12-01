import XCTest
import AppKit
@testable import RustXcode

/// Drives Run → lldb-dap end to end: breakpoint options, watches, stepping, logpoints,
/// breakpoint actions, the (lldb) console and stdin while debugging.
/// Opt in with RX_INTEGRATION=1. macOS asks for Developer Tools Access the first time
/// unless `DevToolsSecurity -enable` was run.
@MainActor
final class DebuggerIntegrationTests: XCTestCase {
    private var dir: URL!

    // 1-based source lines, mirrored as 0-based breakpoint lines below.
    private let source = """
    use std::io::BufRead;

    fn step(i: i32) -> i32 {
        i * 2
    }

    fn main() {
        let mut total = 0;
        for i in 0..5 {
            let d = step(i);
            total += d;
        }
        let mut line = String::new();
        std::io::stdin().lock().read_line(&mut line).unwrap();
        println!("total = {} input = {}", total, line.trim());
    }
    """

    override func setUp() async throws {
        guard ProcessInfo.processInfo.environment["RX_INTEGRATION"] == "1" else { throw XCTSkip("Set RX_INTEGRATION=1") }
        guard DebuggerModel.dapPath != nil else { throw XCTSkip("lldb-dap not found") }
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-debug-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try """
        [package]
        name = "rx_debug_probe"
        version = "0.1.0"
        edition = "2021"
        """.write(to: dir.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        try source.write(to: dir.appendingPathComponent("src/main.rs"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func waitUntil(_ timeout: TimeInterval, _ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { throw Timeout(what) }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private struct Timeout: Error, CustomStringConvertible { let description: String; init(_ d: String) { description = "timed out: \(d)" } }

    private func value(_ ws: Workspace, _ name: String) -> String? {
        ws.debugger.variables.first { $0.name == name }?.value
    }

    func testBreakpointsWatchesSteppingAndStdin() async throws {
        let ws = Workspace(root: dir)
        ws.loadMetadata()
        try await waitUntil(60, "metadata") { ws.activeScheme != nil }
        XCTAssertEqual(ws.activeScheme?.debugExecutable, true)
        let main = dir.appendingPathComponent("src/main.rs").canonical
        ws.breakpoints = []
        ws.debugger.watches = []

        // `i * 2` in step(): ignore the first two hits, so it stops on the third call (i == 2).
        ws.toggleBreakpoint(url: main, line: 3)
        let stepBP = try XCTUnwrap(ws.breakpoint(url: main, line: 3))
        ws.updateBreakpoint(stepBP.id) { $0.ignoreCount = 2 }
        // `let d = step(i);`: logpoint that never stops.
        ws.toggleBreakpoint(url: main, line: 9)
        let logBP = try XCTUnwrap(ws.breakpoint(url: main, line: 9))
        ws.updateBreakpoint(logBP.id) {
            $0.actions = [BreakpointAction(kind: .log, text: "visit {i}")]
            $0.autoContinue = true
        }
        // `total += d;`: conditional breakpoint.
        ws.toggleBreakpoint(url: main, line: 10)
        let condBP = try XCTUnwrap(ws.breakpoint(url: main, line: 10))
        ws.updateBreakpoint(condBP.id) { $0.condition = "i == 3" }
        // `println!`: debugger-command action, then continue automatically.
        ws.toggleBreakpoint(url: main, line: 14)
        let cmdBP = try XCTUnwrap(ws.breakpoint(url: main, line: 14))
        ws.updateBreakpoint(cmdBP.id) {
            $0.actions = [BreakpointAction(kind: .debuggerCommand, text: "expr total * 100")]
            $0.autoContinue = true
        }
        ws.debugger.addWatch("i * 10")

        ws.build.run()
        try await waitUntil(240, "launch") { ws.debugger.state != .idle || ws.console.storage.string.contains("Program ended") }
        let console = { ws.console.storage.string }

        // 1. Ignore count: first stop is the third call of step().
        do {
            try await waitUntil(120, "first stop. Console:\n\(console())") { ws.debugger.isStopped && ws.debugger.selectedFrame != nil && !ws.debugger.variables.isEmpty }
        } catch {
            if console().contains("Developer Tools Access") || ws.debugger.state == .idle {
                XCTFail("LLDB did not stop. Approve the Developer Tools Access prompt or run `sudo DevToolsSecurity -enable`. Console:\n\(console())")
                return
            }
            throw error
        }
        XCTAssertEqual(ws.debugger.selectedFrame?.url, main)
        XCTAssertEqual(ws.debugger.selectedFrame?.line, 3)
        XCTAssertTrue(ws.debugger.selectedFrame?.name.contains("step") == true, ws.debugger.selectedFrame?.name ?? "")
        XCTAssertEqual(value(ws, "i"), "2")
        XCTAssertNotNil(ws.debugger.processID)
        // The Variables menu: Auto finds a local, All also lists the registers, which can be opened.
        let auto = VariablesFilter.auto.apply(to: ws.debugger.variables, nearbyCode: ws.debugger.nearbyCode)
        XCTAssertTrue(auto.contains { $0.name == "i" }, "\(auto.map(\.name)) near \(ws.debugger.nearbyCode)")
        XCTAssertFalse(auto.contains(where: \.isGroup))
        let registers = try XCTUnwrap(ws.debugger.variables.first { $0.isGroup && $0.name.contains("Register") })
        let registerSets = await ws.debugger.fetchVariables(registers.reference)
        XCTAssertFalse(registerSets.isEmpty)
        // Watch expressions are evaluated on every stop.
        await ws.debugger.evaluateWatches()
        XCTAssertEqual(ws.debugger.watchResults["i * 10"]?.value, "20")
        // The (lldb) prompt evaluates commands in the selected frame.
        ws.console.storage.append(NSAttributedString(string: "p i + 1000"))
        ws.console.submitInput()
        try await waitUntil(20, "REPL output") { console().contains("1002") }

        // 2. Step Out returns to main, on the call line.
        ws.updateBreakpoint(stepBP.id) { $0.isEnabled = false }
        ws.debugger.stepOut()
        try await waitUntil(30, "step out") { ws.debugger.isStopped && ws.debugger.selectedFrame?.name.contains("main") == true }
        XCTAssertEqual(ws.debugger.selectedFrame?.line, 9)

        // 3. Condition: the next stop is `total += d` with i == 3 (logpoints keep running).
        ws.debugger.continueExecution()
        try await waitUntil(30, "conditional stop") { ws.debugger.isStopped && ws.debugger.selectedFrame?.line == 10 && self.value(ws, "i") != nil }
        XCTAssertEqual(value(ws, "i"), "3")
        XCTAssertEqual(value(ws, "d"), "6")
        XCTAssertEqual(value(ws, "total"), "6")
        for n in 0...3 { XCTAssertTrue(console().contains("visit \(n)"), "logpoint output for \(n):\n\(console())") }

        // 4. Continue: the program blocks on stdin; type into the console like a user.
        ws.updateBreakpoint(condBP.id) { $0.isEnabled = false }
        ws.debugger.continueExecution()
        try await waitUntil(30, "running and reading stdin") { ws.debugger.state == .running && ws.console.acceptsInput }
        XCTAssertTrue(console().contains("visit 4"))
        ws.console.storage.append(NSAttributedString(string: "hello"))
        ws.console.submitInput()

        // 5. The println breakpoint runs its debugger command and continues; the program exits.
        try await waitUntil(60, "exit") { console().contains("Program ended with exit code: 0") }
        XCTAssertTrue(console().contains("total = 20 input = hello"), console())
        XCTAssertTrue(console().contains("2000"), "debugger-command action output:\n\(console())")
        XCTAssertEqual(ws.debugger.state, .idle)
        XCTAssertFalse(console().contains("exited with status"), "LLDB's own exit line is hidden like in Xcode")
    }
}

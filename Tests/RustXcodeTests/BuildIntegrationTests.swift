import XCTest
@testable import RustXcode

final class LCOVTests: XCTestCase {
    func testParse() {
        let lcov = """
        SF:/tmp/proj/src/lib.rs
        DA:1,3
        DA:2,0
        DA:2,1
        end_of_record
        SF:/elsewhere/dep.rs
        DA:1,1
        end_of_record
        """
        let files = LCOV.parse(lcov, under: URL(fileURLWithPath: "/tmp/proj"))
        XCTAssertEqual(files.count, 1)
        let f = files.values.first!
        XCTAssertEqual(f.lines, [0: 3, 1: 1])
        XCTAssertEqual(f.coveredLines, 2)
        XCTAssertEqual(f.fraction, 1)
    }
}

/// Drives the real BuildController against a real Cargo project. Opt in with RX_INTEGRATION=1.
@MainActor
final class BuildIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        guard ProcessInfo.processInfo.environment["RX_INTEGRATION"] == "1" else { throw XCTSkip("Set RX_INTEGRATION=1") }
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-build-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try """
        [package]
        name = "rx_probe"
        version = "0.1.0"
        edition = "2021"
        """.write(to: dir.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        try """
        pub fn double(x: i32) -> i32 { x * 2 }
        pub fn unused(x: i32) -> i32 { x + 1 }

        fn main() {
            println!("double = {}", double(21));
        }

        #[cfg(test)]
        mod tests {
            use super::*;
            #[test] fn doubles() { assert_eq!(double(2), 4); }
            #[test] fn fails() { assert_eq!(double(2), 5); }
        }
        """.write(to: dir.appendingPathComponent("src/main.rs"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out"); return }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    func testBuildRunTestAndCoverage() async throws {
        let ws = Workspace(root: dir)
        ws.loadMetadata()
        try await waitUntil(60) { ws.activeScheme != nil }
        XCTAssertEqual(ws.activeScheme?.target, "rx_probe")

        // Build
        ws.build.build()
        try await waitUntil(180) { !ws.build.isBuilding && ws.build.activity.result != nil }
        XCTAssertEqual(ws.build.activity.detail, "Build Succeeded")

        // Run: output reaches the console with Xcode's exit message.
        ws.build.run()
        try await waitUntil(120) { ws.console.storage.string.contains("Program ended with exit code: 0") }
        XCTAssertTrue(ws.console.storage.string.contains("double = 42"))

        // Run on an explicit target triple goes through `cargo run --target`.
        let host = await ProcessRunner.capture(ShellEnvironment.which("rustc")!, ["-vV"], in: dir).stdout
            .components(separatedBy: "\n").first { $0.hasPrefix("host:") }!.replacingOccurrences(of: "host: ", with: "")
        ws.destination = Destination(triple: host)
        ws.console.clear()
        ws.build.run()
        try await waitUntil(180) { ws.console.storage.string.contains("Program ended with exit code: 0") }
        XCTAssertTrue(ws.console.storage.string.contains("cargo run --target \(host)"))
        XCTAssertTrue(ws.console.storage.string.contains("double = 42"))
        ws.destination = .host

        // Test: results per test plus a failure issue at the assertion.
        ws.symbolIndex[dir.appendingPathComponent("src/main.rs").canonical] = {
            let ns = (try! String(contentsOf: dir.appendingPathComponent("src/main.rs"), encoding: .utf8)) as NSString
            return RustOutline.parse(tokens: Lexer.tokenize(ns, language: .rust), text: ns)
        }()
        ws.tests.rebuild()
        XCTAssertEqual(ws.tests.items.count, 2)
        ws.build.test()
        try await waitUntil(180) { !ws.build.isTesting && ws.build.activity.detail.hasPrefix("Test") }
        XCTAssertEqual(ws.build.activity.detail, "Test Failed")
        XCTAssertEqual(ws.tests.passedCount, 1)
        XCTAssertEqual(ws.tests.failedCount, 1)
        XCTAssertTrue(ws.issues.sortedIssues.contains { $0.source == .test && $0.line == 11 })

        // Test with code coverage.
        guard await CoverageTools.locate() != nil else { throw XCTSkip("llvm-tools not installed") }
        ws.updateActiveScheme { $0.gatherCoverage = true }
        ws.build.test()
        try await waitUntil(300) { !ws.coverage.isEmpty }
        let file = try XCTUnwrap(ws.coverage[dir.appendingPathComponent("src/main.rs").canonical])
        XCTAssertGreaterThan(file.lines[0] ?? 0, 0, "double() is covered")
        XCTAssertEqual(file.lines[1], 0, "unused() is not covered")
        XCTAssertTrue(ws.build.activity.detail.contains("Coverage"))
    }

    func testArchive() async throws {
        let archives = dir.appendingPathComponent("archives")
        setenv("RX_ARCHIVES_DIR", archives.path, 1)
        defer { unsetenv("RX_ARCHIVES_DIR") }
        let ws = Workspace(root: dir)
        ws.loadMetadata()
        try await waitUntil(60) { ws.activeScheme != nil }

        // Archive: release build packaged with Info.plist, visible to the Organizer.
        var archived: URL?
        ws.build.archive { archived = $0 }
        try await waitUntil(240) { archived != nil }
        let items = ArchiveItem.all(in: archives)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.version, "0.1.0")
        XCTAssertEqual(items.first?.executable, "rx_probe")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: items.first!.executableURL.path))
    }
}

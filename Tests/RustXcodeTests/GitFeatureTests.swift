import XCTest
@testable import RustXcode

@MainActor
final class GitFeatureTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-git-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func git(_ args: [String]) async throws {
        let r = await ProcessRunner.capture(ShellEnvironment.which("git")!, args, in: dir)
        XCTAssertEqual(r.status, 0, r.stderr)
    }

    func testParseRemovedAdded() {
        let (removed, added) = GitModel.parseRemovedAdded("@@ -2,2 +2,3 @@\n-a\n-b\n+c\n+d\n+e\n@@ -10 +11,0 @@\n-x\n")
        XCTAssertEqual(removed, [1, 2, 9])
        XCTAssertEqual(added, [1, 2, 3])
    }

    func testBlameHeadContentAndDiff() async throws {
        let file = dir.appendingPathComponent("src/main.rs")
        try "fn main() {\n    println!(\"a\");\n}\n".write(to: file, atomically: true, encoding: .utf8)
        try await git(["init", "-q"])
        try await git(["-c", "user.name=Ada", "-c", "user.email=ada@example.com", "add", "."])
        try await git(["-c", "user.name=Ada", "-c", "user.email=ada@example.com", "commit", "-q", "-m", "Initial import"])
        try "fn main() {\n    println!(\"b\");\n    println!(\"c\");\n}\n".write(to: file, atomically: true, encoding: .utf8)

        let ws = Workspace(root: dir)
        ws.git.isRepository = true
        let blame = await ws.git.blame(file)
        XCTAssertEqual(blame.count, 4)
        XCTAssertEqual(blame[0].author, "Ada")
        XCTAssertEqual(blame[0].summary, "Initial import")
        XCTAssertNotNil(blame[0].date)
        XCTAssertTrue(blame[1].isUncommitted)
        XCTAssertEqual(blame[1].author, "Not Committed Yet")
        XCTAssertEqual(blame[3].author, "Ada")

        let head = await ws.git.headContent(file)
        XCTAssertEqual(head, "fn main() {\n    println!(\"a\");\n}\n")
        let current = try String(contentsOf: file, encoding: .utf8)
        let (removed, added) = await ws.git.diffLines(old: head ?? "", new: current)
        XCTAssertEqual(removed, [1])
        XCTAssertEqual(added, [1, 2])

        // The comparison tab opens next to the file.
        ws.openFile(file, permanent: true)
        ws.openComparison()
        XCTAssertEqual(ws.activeTab?.content, .comparison(file.canonical))
        XCTAssertEqual(ws.tabs.count, 2)
    }

    func testChangeBarsFollowUnsavedEdits() async throws {
        let file = dir.appendingPathComponent("src/main.rs").canonical
        try "a\nb\nc\n".write(to: file, atomically: true, encoding: .utf8)
        try await git(["init", "-q"])
        try await git(["add", "."])
        try await git(["-c", "user.name=Ada", "-c", "user.email=ada@example.com", "commit", "-q", "-m", "Initial import"])
        let ws = Workspace(root: dir)
        ws.git.isRepository = true
        let doc = try XCTUnwrap(ws.openFile(file, permanent: true))
        _ = doc.makeEditorView()
        doc.textView?.insertText("new\n", replacementRange: NSRange(location: 2, length: 0))
        XCTAssertTrue(doc.isDirty)
        let deadline = Date().addingTimeInterval(10)
        while ws.git.lineChanges[file] != [1: .added], Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(ws.git.lineChanges[file], [1: .added])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "a\nb\nc\n")
    }
}

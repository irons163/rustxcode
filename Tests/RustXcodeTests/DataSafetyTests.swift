import XCTest
import AppKit
import SwiftUI
@testable import RustXcode

/// Nothing the user wrote may be lost or corrupted by saving, closing, replacing, moving or deleting.
@MainActor
final class DataSafetyTests: XCTestCase {
    private var dir: URL!
    private var ws: Workspace!
    private var failures: [Error] = []
    private var answer: SaveFailureChoice = .cancel

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-safe-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        ws = Workspace(root: dir)
        ws.resolveSaveFailure = { [unowned self] _, error in failures.append(error); return answer }
    }

    override func tearDown() async throws {
        ws = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func file(_ name: String, _ text: String) throws -> URL {
        let url = dir.appendingPathComponent(name).canonical
        try Data(text.utf8).write(to: url)
        return url
    }

    private func contents(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }

    private func append(_ text: String, to doc: EditorDocument) {
        let end = doc.lineIndex.position(of: doc.storage.length)
        doc.apply([TextEdit(fileURL: doc.url, startLine: end.line, startColumn: end.column, endLine: end.line, endColumn: end.column, newText: text)])
    }

    func testNonUTF8AndBinaryFilesAreNeverOverwritten() throws {
        for bytes in [Data([0x63, 0x61, 0x66, 0xE9]), Data([0x41, 0x00, 0x42])] {
            let url = dir.appendingPathComponent("data.txt").canonical
            try bytes.write(to: url)
            let doc = EditorDocument(url: url, workspace: nil)
            XCTAssertNotNil(doc.loadError)
            XCTAssertThrowsError(try doc.save(overwriting: true))
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    func testSaveKeepsCRLFAndPermissions() throws {
        let url = try file("run.sh", "a\r\nb\r\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        let doc = try XCTUnwrap(ws.openFile(url, permanent: true))
        append("c\n", to: doc)
        XCTAssertTrue(ws.save(doc))
        XCTAssertEqual(try contents(url), "a\r\nb\r\nc\r\n")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o755)
    }

    func testOutsideChangesAreNotOverwrittenWithoutAsking() throws {
        let url = try file("a.rs", "one\n")
        let doc = try XCTUnwrap(ws.openFile(url, permanent: true))
        append("mine\n", to: doc)
        try Data("theirs\n".utf8).write(to: url)

        XCTAssertFalse(ws.save(doc))
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(try contents(url), "theirs\n")
        XCTAssertTrue(doc.isDirty)

        // Cancelling keeps the tab, and the window or app, open.
        let tab = try XCTUnwrap(ws.activeTabID)
        ws.closeTab(tab)
        XCTAssertEqual(ws.activeTabID, tab)
        XCTAssertFalse(ws.prepareToClose())

        answer = .overwrite
        XCTAssertTrue(ws.save(doc))
        XCTAssertEqual(try contents(url), "one\nmine\n")
    }

    func testDiscardShowsTheVersionOnDisk() throws {
        let url = try file("a.rs", "one\n")
        let doc = try XCTUnwrap(ws.openFile(url, permanent: true))
        append("mine\n", to: doc)
        try Data("theirs\n".utf8).write(to: url)
        answer = .discard
        XCTAssertTrue(ws.save(doc))
        XCTAssertEqual(doc.text, "theirs\n")
        XCTAssertFalse(doc.isDirty)
        XCTAssertEqual(try contents(url), "theirs\n")
    }

    func testRewritingTheSameContentsIsNotAConflict() throws {
        let url = try file("a.rs", "one\n")
        let doc = try XCTUnwrap(ws.openFile(url, permanent: true))
        append("mine\n", to: doc)
        try Data("one\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        XCTAssertTrue(ws.save(doc))
        XCTAssertTrue(failures.isEmpty)
    }

    func testFailedSaveKeepsTabOpen() throws {
        let sub = dir.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let url = try file("locked/a.rs", "one\n")
        let doc = try XCTUnwrap(ws.openFile(url, permanent: true))
        append("mine\n", to: doc)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sub.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sub.path) }
        ws.closeTab(try XCTUnwrap(ws.activeTabID))
        XCTAssertEqual(failures.count, 1)
        XCTAssertTrue(ws.documents[url] === doc)
        XCTAssertEqual(doc.text, "one\nmine\n")
    }

    func testReplaceAllUsesCurrentTextAndHandlesCRLF() throws {
        let open = try file("open.rs", "foo bar\n")
        let crlf = try file("crlf.rs", "x\r\nx\r\nfoo\r\n")
        let doc = try XCTUnwrap(ws.openFile(open, permanent: true))
        ws.find.query = "foo"
        ws.find.replacement = "baz"
        ws.find.results = [open, crlf].map { FindFileResult(url: $0, matches: []) }
        // The text moves after the search ran.
        doc.apply([TextEdit(fileURL: open, startLine: 0, startColumn: 0, endLine: 0, endColumn: 0, newText: "// new line\n")])
        ws.find.replaceAll()
        XCTAssertEqual(try contents(open), "// new line\nbaz bar\n")
        XCTAssertEqual(try contents(crlf), "x\r\nx\r\nbaz\r\n")
        XCTAssertNil(ws.documents[crlf], "files without a tab are released after saving")
    }

    func testRegexReplaceKeepsContext() throws {
        let url = try file("a.rs", "let a = 1; b = 2;\n")
        ws.find.style = .regex
        ws.find.query = #"(?<=let )(\w+)"#
        ws.find.replacement = "my_$1"
        ws.find.results = [FindFileResult(url: url, matches: [])]
        ws.find.replaceAll()
        XCTAssertEqual(try contents(url), "let my_a = 1; b = 2;\n")
    }

    func testMovingAFolderKeepsOpenFilesSaving() throws {
        let url = try file("src/a.rs", "one\n")
        let doc = try XCTUnwrap(ws.openFile(url, permanent: true))
        ws.breakpoints = [Breakpoint(fileURL: url, line: 0)]
        append("two\n", to: doc)
        ws.renameItem(dir.appendingPathComponent("src"), to: "lib")
        let moved = dir.appendingPathComponent("lib/a.rs").canonical
        XCTAssertEqual(doc.url, moved)
        XCTAssertTrue(ws.activeDocument === doc)
        XCTAssertEqual(ws.breakpoints.first?.fileURL, moved)
        XCTAssertTrue(ws.save(doc))
        XCTAssertEqual(try contents(moved), "one\ntwo\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testDeletedFilesDoNotComeBack() throws {
        let url = try file("src/a.rs", "one\n")
        let doc = try XCTUnwrap(ws.openFile(url, permanent: true))
        append("two\n", to: doc)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("src"))
        ws.forgetItems([dir.appendingPathComponent("src").canonical])
        XCTAssertTrue(ws.tabs.isEmpty)
        XCTAssertTrue(failures.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testWorkspaceEditRenamesModuleFile() throws {
        let main = try file("src/main.rs", "mod old;\n")
        let old = try file("src/old.rs", "pub fn f() {}\n")
        let new = dir.appendingPathComponent("src/new.rs").canonical
        let edit: JSON = ["documentChanges": [
            ["kind": "rename", "oldUri": .string(old.absoluteString), "newUri": .string(new.absoluteString)],
            ["textDocument": ["uri": .string(main.absoluteString), "version": nil],
             "edits": [["range": ["start": ["line": 0, "character": 4], "end": ["line": 0, "character": 7]], "newText": "new"]]],
        ]]
        ws.applyWorkspaceEdit(edit, service: ws.lsp)
        XCTAssertEqual(try contents(main), "mod new;\n")
        XCTAssertEqual(try contents(new), "pub fn f() {}\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    func testCodeReviewEditsTheOpenDocument() throws {
        let url = try file("src/a.rs", "one\n")
        ws.openComparison(url)
        let tab = try XCTUnwrap(ws.activeTab)
        let doc = try XCTUnwrap(ws.activeDocument)
        let tv = doc.makeEditorView(pane: tab.id).textView
        XCTAssertTrue(tv.isEditable)
        tv.setSelectedRange(NSRange(location: 4, length: 0))
        tv.insertText("two\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        doc.lineTints[tab.id] = [1: .green]
        XCTAssertNotNil(tv.lineBackgrounds[1])
        ws.closeTab(tab.id)
        XCTAssertEqual(try contents(url), "one\ntwo\n")
        XCTAssertNil(ws.documents[url])
    }

    func testGitCommitSavesFirstAndDiscardRestoresTheEditor() async throws {
        let git = try XCTUnwrap(ShellEnvironment.which("git"))
        func run(_ args: [String]) async -> String {
            let r = await ProcessRunner.capture(git, args, in: dir)
            XCTAssertEqual(r.status, 0, "git \(args): \(r.stderr)")
            return r.stdout
        }
        _ = await run(["init", "-q"])
        _ = await run(["config", "user.name", "Ada"])
        _ = await run(["config", "user.email", "ada@example.com"])
        _ = await run(["config", "commit.gpgsign", "false"])
        let a = try file("src/a.rs", "one\n"), b = try file("src/b.rs", "fn renamed_file() {}\n")
        _ = await run(["add", "."])
        _ = await run(["commit", "-qm", "first"])

        // A commit includes unsaved edits and both halves of a rename.
        let doc = try XCTUnwrap(ws.openFile(a, permanent: true))
        append("two\n", to: doc)
        _ = await run(["mv", "src/b.rs", "src/c.rs"])
        let c = dir.appendingPathComponent("src/c.rs").canonical
        try await refreshGit { self.ws.git.changes.contains { $0.url == c && $0.original == b } }
        let (ok, output) = await ws.git.commit(message: "second", files: [a, c])
        XCTAssertTrue(ok, output)
        let committed = await run(["show", "HEAD:src/a.rs"])
        XCTAssertEqual(committed, "one\ntwo\n")
        let status = await run(["status", "--porcelain"])
        XCTAssertEqual(status, "")

        // Discarding also drops unsaved edits, so saving can't bring them back.
        try Data("changed\n".utf8).write(to: a)
        doc.reloadIfChangedOnDisk()
        append("unsaved\n", to: doc)
        try await refreshGit { self.ws.git.statuses[a] == .modified }
        await ws.git.discard(a)
        XCTAssertEqual(doc.text, "one\ntwo\n")
        XCTAssertFalse(doc.isDirty)
    }

    private func refreshGit(until condition: () -> Bool) async throws {
        ws.git.refresh()
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "git status didn't update")
    }

    func testCodeReviewViewUpdatesItsDifferencesWhileEditing() async throws {
        let git = try XCTUnwrap(ShellEnvironment.which("git"))
        let url = try file("src/a.rs", "one\n")
        for args in [["init", "-q"], ["add", "."],
                     ["-c", "user.name=Ada", "-c", "user.email=ada@example.com", "-c", "commit.gpgsign=false", "commit", "-qm", "first"]] {
            let r = await ProcessRunner.capture(git, args, in: dir)
            XCTAssertEqual(r.status, 0, r.stderr)
        }
        ws.openComparison(url)
        let tab = try XCTUnwrap(ws.activeTab)
        let doc = try XCTUnwrap(ws.activeDocument)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ComparisonView(url: url, editorKey: tab.id).environment(ws))
        window.orderBack(nil)
        defer { window.close() }
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        }
        try await wait { doc.lineTints[tab.id] != nil }
        XCTAssertEqual(doc.lineTints[tab.id]?.count, 0, "no differences yet")
        XCTAssertTrue(doc.makeEditorView(pane: tab.id).window === window, "the editable side is on screen")
        append("two\n", to: doc)
        try await wait { doc.lineTints[tab.id]?[1] != nil }
        XCTAssertNotNil(doc.lineTints[tab.id]?[1], "the new line is marked as changed")
    }

    func testWorkspaceWindowStaysOpenWhenSavingIsCancelled() async throws {
        let url = try file("src/a.rs", "one\n")
        let doc = try XCTUnwrap(ws.openFile(url, permanent: true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WorkspaceView(workspace: ws))
        window.orderBack(nil)
        defer { window.close() }
        for _ in 0..<60 where !(window.delegate is WindowCloseGuard) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(window.delegate is WindowCloseGuard, "the view installs the guard")

        append("mine\n", to: doc)
        try Data("theirs\n".utf8).write(to: url)
        window.performClose(nil)
        XCTAssertTrue(window.isVisible, "cancelling keeps the window open")
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(doc.text, "one\nmine\n")

        answer = .overwrite
        window.performClose(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(try contents(url), "one\nmine\n")
    }

    func testCloseGuardKeepsWindowOpenAndForwards() {
        final class Original: NSObject, NSWindowDelegate {
            var resized = false
            func windowDidResize(_ notification: Notification) { resized = true }
        }
        let original = Original()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = original
        var allow = false
        let closeGuard = WindowCloseGuard(window: window) { allow }
        XCTAssertFalse(closeGuard.windowShouldClose(window))
        allow = true
        XCTAssertTrue(closeGuard.windowShouldClose(window))
        window.setContentSize(NSSize(width: 200, height: 200))
        XCTAssertTrue(original.resized)
        window.delegate = nil
    }

    func testWritingToAnExitedServerDoesNotCrash() async throws {
        let transport = JSONRPCTransport()
        // Closes its input but keeps running, so writes hit a broken pipe.
        try transport.start(executable: "/bin/sh", arguments: ["-c", "exec 0<&-; sleep 2"], directory: dir)
        try await Task.sleep(for: .milliseconds(300))
        for _ in 0..<5 { transport.send(["jsonrpc": "2.0", "method": "ping"]) }
        try await Task.sleep(for: .milliseconds(300))
        transport.terminate()
    }

    func testCaptureTimesOutEvenIfTheChildIgnoresSIGTERM() async {
        let start = Date()
        _ = await ProcessRunner.capture("/bin/sh", ["-c", "trap '' TERM; while :; do :; done"], in: dir, timeout: 0.5)
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }
}

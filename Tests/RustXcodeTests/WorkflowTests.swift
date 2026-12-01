import Observation
import XCTest
import AppKit
@testable import RustXcode

/// Workflows that previously were only exercised by hand.
@MainActor
final class WorkflowTests: XCTestCase {
    private var dir: URL!
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-flow-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try """
        use std::fmt;
        mod util;

        pub struct Point { pub x: f64 }

        fn main() {
            let point = Point { x: 1.0 };
            let unused = 5;
            println!("{}", point.x);
        }
        """.write(to: dir.appendingPathComponent("src/main.rs"), atomically: true, encoding: .utf8)
        try "pub fn helper() -> u32 { 7 }\n".write(to: dir.appendingPathComponent("src/util.rs"), atomically: true, encoding: .utf8)
        AppSettings.shared.useSpaces = true
        AppSettings.shared.indentWidth = 4
    }

    override func tearDown() async throws {
        windows.forEach { $0.close() }
        try? FileManager.default.removeItem(at: dir)
    }

    private var mainURL: URL { dir.appendingPathComponent("src/main.rs").canonical }

    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out"); return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func git(_ args: [String], in d: URL) async -> (Int32, String) {
        let r = await ProcessRunner.capture(ShellEnvironment.which("git")!, ["-c", "user.name=Ada", "-c", "user.email=ada@example.com"] + args, in: d)
        return (r.status, r.stdout + r.stderr)
    }

    // MARK: Completion popup

    func testCompletionPopupFiltersAndInsertsSnippet() throws {
        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        let container = doc.makeEditorView(pane: ws.activePaneID)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = container
        window.orderFrontRegardless()
        windows.append(window)
        let tv = container.textView
        let anchor = NSMaxRange(tv.nsText.range(of: "point.x"))
        tv.setSelectedRange(NSRange(location: anchor, length: 0))
        tv.insertText("dis", replacementRange: NSRange(location: NSNotFound, length: 0))
        func item(_ id: Int, _ label: String, _ insert: String, snippet: Bool, sort: String) -> CompletionItem {
            CompletionItem(id: id, label: label, kind: 2, detail: "fn(&self) -> f64", labelDetail: nil, documentation: "Distance.",
                           sortText: sort, filterText: label, insertText: insert, isSnippet: snippet, editRange: nil,
                           additionalEdits: [], deprecated: false, raw: .null)
        }
        let completion = doc.controller.completion
        completion.present(items: [item(0, "abs", "abs()", snippet: false, sort: "1"),
                                   item(1, "distance", "distance(${1:other})", snippet: true, sort: "2"),
                                   item(2, "display", "display()", snippet: false, sort: "3")], wordStart: anchor)
        XCTAssertEqual(completion.filtered.map(\.item.label), ["distance", "display"])   // fuzzy "dis", abs filtered out
        // (The panel hides while the app is inactive, as the test runner always is, so check the list itself.)
        completion.accept()
        XCTAssertFalse(completion.isVisible)
        XCTAssertTrue(doc.text.contains("point.xdistance(<#other#>)"))
        XCTAssertEqual(tv.nsText.substring(with: tv.selectedRange()), "<#other#>")   // first placeholder selected
    }

    // MARK: Fix-its

    func testRustcSuggestionBecomesFixIt() throws {
        let json = """
        {"$message_type":"diagnostic","message":"unused variable: `unused`","code":{"code":"unused_variables","explanation":null},"level":"warning",
         "spans":[{"file_name":"src/main.rs","byte_start":0,"byte_end":0,"line_start":8,"line_end":8,"column_start":9,"column_end":15,"is_primary":true,
         "text":[{"text":"    let unused = 5;","highlight_start":9,"highlight_end":15}],"label":null,"suggested_replacement":null,"suggestion_applicability":null,"expansion":null}],
         "children":[{"message":"if this is intentional, prefix it with an underscore","code":null,"level":"help",
          "spans":[{"file_name":"src/main.rs","byte_start":0,"byte_end":0,"line_start":8,"line_end":8,"column_start":9,"column_end":15,"is_primary":true,
          "text":[{"text":"    let unused = 5;","highlight_start":9,"highlight_end":15}],"label":null,"suggested_replacement":"_unused","suggestion_applicability":"MachineApplicable","expansion":null}],
          "children":[],"rendered":null}],"rendered":"warning: unused variable"}
        """
        let diag = try JSONDecoder().decode(RustcDiagnostic.self, from: Data(json.utf8))
        let issue = try XCTUnwrap(Issue.fromRustc(diag, workspaceRoot: dir))
        XCTAssertEqual(issue.line, 7)
        XCTAssertEqual(issue.fixIts.count, 1)
        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        ws.applyFixIt(issue.fixIts[0])
        XCTAssertTrue(doc.text.contains("let _unused = 5;"))
    }

    /// The "remove this `mut`" warning on line 4 of a small file, as reported by a build.
    private func mutIssue() throws -> Issue {
        try "use std::fmt;\n\nfn main() {\n    let mut square = 4;\n    println!(\"{square}\");\n}\n".write(to: mainURL, atomically: true, encoding: .utf8)
        let span = """
        {"file_name":"src/main.rs","line_start":4,"line_end":4,"column_start":9,"column_end":13,"is_primary":true,
         "text":[{"text":"    let mut square = 4;"}],"label":null,"suggested_replacement":%@,"expansion":null}
        """
        let json = "{\"message\":\"variable does not need to be mutable\",\"code\":{\"code\":\"unused_mut\"},\"level\":\"warning\",\"spans\":["
            + span.replacingOccurrences(of: "%@", with: "null")
            + "],\"children\":[{\"message\":\"remove this `mut`\",\"code\":null,\"level\":\"help\",\"spans\":["
            + span.replacingOccurrences(of: "%@", with: "\"\"") + "],\"children\":[],\"rendered\":null}],\"rendered\":null}"
        return try XCTUnwrap(Issue.fromRustc(JSONDecoder().decode(RustcDiagnostic.self, from: Data(json.utf8)), workspaceRoot: dir))
    }

    private func insert(_ text: String, at location: Int, in doc: EditorDocument) {
        doc.textView?.insertText(text, replacementRange: NSRange(location: location, length: 0))
    }

    func testFixItFollowsEditsAboveIt() throws {
        let issue = try mutIssue()
        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        _ = doc.makeEditorView()
        ws.issues.appendBuild(issue)
        insert("fn extra() {\n}\n", at: doc.offset(line: 1, column: 0), in: doc)
        let moved = try XCTUnwrap(ws.issues.buildIssues.first)
        XCTAssertEqual(moved.line, 5)
        ws.applyFixIt(moved.fixIts[0])
        XCTAssertTrue(doc.text.contains("    let square = 4;"), doc.text)
        XCTAssertTrue(doc.text.contains("fn extra() {\n}\n"), doc.text)
    }

    func testFixItIsNeverAppliedTwiceOrToChangedCode() throws {
        let issue = try mutIssue()
        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        _ = doc.makeEditorView()
        ws.issues.appendBuild(issue)
        let fix = issue.fixIts[0]
        ws.applyFixIt(fix)
        let fixed = doc.text
        XCTAssertTrue(fixed.contains("    let square = 4;"), fixed)
        ws.applyFixIt(fix)
        XCTAssertEqual(doc.text, fixed)
        // The line was edited since the build: its columns mean something else now.
        insert("pub ", at: doc.nsText.range(of: "let square").location, in: doc)
        let edited = doc.text
        ws.applyFixIt(fix)
        XCTAssertEqual(doc.text, edited)
    }

    func testLineMapFollowsAndRejectsChanges() {
        let old = "a\nb\nc\nd\n"
        let moved = LineMap(old: old, new: "x\ny\na\nb\nc2\nd\n")
        XCTAssertEqual(moved.exact(1), 3)
        XCTAssertNil(moved.exact(2))
        XCTAssertEqual(moved.nearest(2), 4)
        XCTAssertEqual(moved.nearest(3), 5)
        XCTAssertEqual(LineMap(old: old, new: "d\n").nearest(1), 0)
        XCTAssertEqual(LineMap(old: old, new: "").nearest(4), 0)
        // Separate changes, with lines in common between them.
        let apart = LineMap(old: "1\n2\n3\n4\n5\n", new: "0\n1\n3\n4\nnew\n5\n")
        XCTAssertEqual([0, 1, 2, 3, 4].map { apart.exact($0) }, [1, nil, 2, 3, 5])

        func edit(_ line: Int) -> TextEdit { TextEdit(fileURL: mainURL, startLine: line, startColumn: 0, endLine: line, endColumn: 0, newText: "use z;\n") }
        XCTAssertEqual(LineMap(old: old, new: old).move(edit(0))?.startLine, 0)
        XCTAssertEqual(LineMap(old: old, new: "x\n" + old).move(edit(1))?.startLine, 2)
        XCTAssertNil(moved.move(edit(2)))                                              // changed
        XCTAssertNil(LineMap(old: old, new: "use z;\n" + old).move(edit(0)))            // already inserted
        XCTAssertNil(LineMap(old: old, new: "a\nuse z;\nb\nc\nd\n").move(edit(1)))
        XCTAssertNil(LineMap(old: old, new: old).move(edit(9)))
    }

    func testInsertingLinesAtTheStartOfALineMovesItsBreakpoint() throws {
        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        _ = doc.makeEditorView()
        ws.toggleBreakpoint(url: doc.url, line: 6)
        insert("// above\n", at: doc.offset(line: 6, column: 0), in: doc)
        XCTAssertEqual(ws.breakpoints.map(\.line), [7])
        insert("\n", at: doc.offset(line: 7, column: 4), in: doc)      // splitting a line leaves it in place
        XCTAssertEqual(ws.breakpoints.map(\.line), [7])
        ws.removeBreakpoint(url: doc.url, line: 7)
    }

    func testBreakpointsAndFixesFollowWholesaleChanges() throws {
        let issue = try mutIssue()
        let original = try String(contentsOf: mainURL, encoding: .utf8)
        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        _ = doc.makeEditorView()
        ws.toggleBreakpoint(url: doc.url, line: 4)
        defer { ws.breakpoints = [] }
        ws.issues.appendBuild(issue)
        func positions() -> [Int?] { [ws.breakpoints.first?.line, ws.issues.buildIssues.first?.line, ws.issues.buildIssues.first?.fixIts.first?.edits.first?.startLine] }

        // Discarding unsaved edits puts everything back.
        insert("// x\n// y\n", at: doc.offset(line: 1, column: 0), in: doc)
        XCTAssertEqual(positions(), [6, 5, 5])
        try doc.revertToDisk()
        XCTAssertEqual(doc.text, original)
        XCTAssertEqual(positions(), [4, 3, 3])

        // Another application changes the file.
        try ("// top\n" + original).write(to: mainURL, atomically: true, encoding: .utf8)
        try doc.revertToDisk()
        XCTAssertEqual(positions(), [5, 4, 4])

        // Several edits at once (formatting, renaming, fixes), and undoing them.
        func line(_ l: Int) -> TextEdit { TextEdit(fileURL: mainURL, startLine: l, startColumn: 0, endLine: l, endColumn: 0, newText: "// new\n") }
        doc.apply([line(0), line(2)])
        XCTAssertEqual(positions(), [7, 6, 6])
        doc.undoManager.undo()
        XCTAssertEqual(positions(), [5, 4, 4])
        ws.applyFixIt(try XCTUnwrap(ws.issues.buildIssues.first?.fixIts.first))
        XCTAssertTrue(doc.text.contains("    let square = 4;"), doc.text)
    }

    func testEditingAFileWithoutAnEditorMovesItsBreakpoints() throws {
        let ws = Workspace(root: dir)
        ws.breakpoints = []
        ws.toggleBreakpoint(url: mainURL, line: 7)
        defer { ws.breakpoints = [] }
        ws.applyEdits([TextEdit(fileURL: mainURL, startLine: 0, startColumn: 0, endLine: 0, endColumn: 0, newText: "// new\n")], to: mainURL)
        XCTAssertEqual(ws.breakpoints.map(\.line), [8])
    }

    // MARK: Navigation without rust-analyzer

    func testJumpToDefinitionFallsBackToSymbolIndex() async throws {
        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        doc.reparseSymbols(immediately: true)
        ws.symbolIndex[mainURL] = doc.symbols
        let usage = doc.nsText.range(of: "Point {", options: .backwards).location
        ws.jumpToDefinition(in: doc, at: usage + 1)
        try await waitUntil { doc.textView?.selectedRange() == doc.nsText.range(of: "Point") }
    }

    func testGoToLine() throws {
        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        let tv = try XCTUnwrap(doc.textView)
        tv.goToLine(5)
        XCTAssertEqual(doc.lineIndex.line(at: tv.selectedRange().location), 5)
        tv.goToLine(3, select: true)
        XCTAssertEqual(tv.nsText.substring(with: tv.selectedRange()), "pub struct Point { pub x: f64 }")
    }

    // MARK: Find navigator & Open Quickly

    func testFindInProjectAndReplaceAll() async throws {
        let ws = Workspace(root: dir)
        ws.reloadTree()
        try await waitUntil { ws.fileTree != nil }
        ws.find.query = "helper"
        ws.find.search()
        try await waitUntil { !ws.find.results.isEmpty }
        XCTAssertEqual(ws.find.results.count, 1)
        XCTAssertEqual(ws.find.summary, "1 result in 1 file")
        ws.find.ignoreCase = false
        ws.find.query = "point"
        ws.find.matching = .matchingWord
        ws.find.search()
        try await waitUntil { ws.find.results.first?.matches.count == 2 }
        ws.find.replacement = "origin"
        ws.find.replaceAll()
        let text = try String(contentsOf: mainURL, encoding: .utf8)
        XCTAssertTrue(text.contains("let origin = Point { x: 1.0 };"))
        XCTAssertTrue(text.contains("origin.x"))
        XCTAssertTrue(text.contains("pub struct Point"), "Matching Case leaves the type name alone")
    }

    func testOpenQuicklyRanking() async throws {
        let ws = Workspace(root: dir)
        ws.reloadTree()
        try await waitUntil { ws.fileTree != nil }
        try await waitUntil { ws.symbolIndex[mainURL] != nil }
        let files = OpenQuicklyView.search("mrs", in: ws)
        XCTAssertEqual(files.first?.title, "main.rs")
        let symbols = OpenQuicklyView.search("Point", in: ws)
        XCTAssertEqual(symbols.first?.title, "Point")
        XCTAssertEqual(symbols.first?.kind, .structType)
        XCTAssertNotNil(symbols.first?.range)
    }

    // MARK: New File, snippets, layout

    func testNewFileAddsModDeclaration() throws {
        let ws = Workspace(root: dir)
        _ = ws.createFile(named: "geometry.rs", in: dir.appendingPathComponent("src"), contents: "\n")
        ws.addModDeclaration("geometry", inFolder: dir.appendingPathComponent("src"))
        let text = try String(contentsOf: mainURL, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("use std::fmt;\nmod util;\nmod geometry;\n"))
        ws.addModDeclaration("geometry", inFolder: dir.appendingPathComponent("src"))
        XCTAssertEqual(try String(contentsOf: mainURL, encoding: .utf8).components(separatedBy: "mod geometry;").count, 2, "not duplicated")
    }

    func testSnippetInsertionIndentsAndSelectsPlaceholder() throws {
        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        let tv = try XCTUnwrap(doc.textView)
        let loc = NSMaxRange(doc.nsText.range(of: "    let unused = 5;\n")) + 4
        tv.setSelectedRange(NSRange(location: loc, length: 0))
        tv.insertSnippet(CodeSnippet.all.first { $0.title == "for loop" }!.code)
        XCTAssertTrue(doc.text.contains("    for <#item#> in <#collection#> {\n        <#body#>\n    }"))
        XCTAssertEqual(tv.nsText.substring(with: tv.selectedRange()), "<#item#>")
    }

    func testLayoutRestoreWithSplitEditors() throws {
        let ws = Workspace(root: dir)
        ws.openFile(mainURL, permanent: true)
        ws.addEditor(axis: .vertical)
        ws.openFile(dir.appendingPathComponent("src/util.rs"), permanent: true)
        ws.showInspector = false
        ws.saveLayout()
        let reopened = Workspace(root: dir)
        reopened.restoreLayout()
        XCTAssertEqual(reopened.panes.count, 2)
        XCTAssertEqual(reopened.splitAxis, .vertical)
        XCTAssertEqual(reopened.panes[1].tabs.count, 2)
        XCTAssertFalse(reopened.showInspector)
    }

    // MARK: Breakpoints follow edits

    func testBreakpointsMoveWithInsertedLines() throws {
        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        ws.toggleBreakpoint(url: mainURL, line: 7)
        let tv = try XCTUnwrap(doc.textView)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.insertText("// a\n// b\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(ws.breakpoints.first?.line, 9)
    }

    // MARK: Git

    func testCommitPushAndPullWithLocalRemote() async throws {
        let remote = dir.appendingPathComponent("remote.git")
        _ = await git(["init", "-q", "--bare", remote.path], in: dir)
        _ = await git(["init", "-q", "-b", "main"], in: dir)
        _ = await git(["remote", "add", "origin", remote.path], in: dir)
        try "/remote.git\n".write(to: dir.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        let ws = Workspace(root: dir)
        setenv("GIT_AUTHOR_NAME", "Ada", 1); setenv("GIT_AUTHOR_EMAIL", "ada@example.com", 1)
        setenv("GIT_COMMITTER_NAME", "Ada", 1); setenv("GIT_COMMITTER_EMAIL", "ada@example.com", 1)
        ws.git.refresh()
        try await waitUntil { ws.git.isRepository && !ws.git.changes.isEmpty }
        let (ok, out) = await ws.git.commit(message: "First", files: ws.git.changes.map(\.url))
        XCTAssertTrue(ok, out)
        await ws.git.push()
        let (_, remoteLog) = await git(["--git-dir", remote.path, "log", "--oneline"], in: dir)
        XCTAssertTrue(remoteLog.contains("First"))

        // Another clone pushes a change; Pull fast-forwards.
        let other = dir.appendingPathComponent("other")
        _ = await git(["clone", "-q", remote.path, other.path], in: dir)
        try "// more\n".write(to: other.appendingPathComponent("src/util.rs"), atomically: true, encoding: .utf8)
        _ = await git(["commit", "-q", "-am", "Second"], in: other)
        _ = await git(["push", "-q"], in: other)
        await ws.git.pull()
        let text = try String(contentsOf: dir.appendingPathComponent("src/util.rs"), encoding: .utf8)
        XCTAssertEqual(text, "// more\n")
        let history = await ws.git.log(arguments: ["-n", "5"])
        XCTAssertEqual(history.map(\.message), ["Second", "First"])
    }

    // MARK: New Project templates

    func testProjectTemplatesCreateValidPackages() async throws {
        guard AppSettings.shared.resolvedCargo != nil else { throw XCTSkip("cargo not installed") }
        for kind in [ProjectTemplate.Kind.binary, .library, .procMacro, .wasm, .workspace] {
            let dest = dir.appendingPathComponent("new-\(kind)")
            let (ok, message) = await ProjectCreator.create(kind: kind, at: dest, edition: "2021", git: false)
            XCTAssertTrue(ok, "\(kind): \(message)")
            let manifest = try String(contentsOf: dest.appendingPathComponent("Cargo.toml"), encoding: .utf8)
            switch kind {
            case .procMacro: XCTAssertTrue(manifest.contains("proc-macro = true"))
            case .wasm: XCTAssertTrue(manifest.contains("cdylib"))
            case .workspace: XCTAssertTrue(manifest.contains("[workspace]"))
            default: XCTAssertTrue(manifest.contains("edition = \"2021\""))
            }
            let meta = await ProcessRunner.capture(AppSettings.shared.resolvedCargo!, ["metadata", "--no-deps", "--format-version", "1"], in: dest)
            XCTAssertEqual(meta.status, 0, "\(kind): \(meta.stderr)")
        }
    }

    /// The editor's issue count reads this, so it has to update when issues change.
    func testIssuesOfAFileAreObserved() {
        let store = IssueStore()
        let url = URL(fileURLWithPath: "/tmp/observed.rs")
        let changed = expectation(description: "observed")
        withObservationTracking { _ = store.issues(for: url) } onChange: { changed.fulfill() }
        store.appendBuild(Issue(severity: .warning, message: "unused", fileURL: url, source: .build))
        wait(for: [changed], timeout: 1)
    }

    /// An edit that moves neither the cursor nor the saved state must still update the counts.
    func testDocumentCountsAreObservedAfterEveryEdit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rx-counts-\(UUID().uuidString).rs")
        try "let mut a = 1;\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let doc = EditorDocument(url: url, workspace: nil)
        doc.isDirty = true
        let changed = expectation(description: "observed")
        changed.expectedFulfillmentCount = 2
        withObservationTracking { _ = doc.characterCount } onChange: { changed.fulfill() }
        withObservationTracking { _ = doc.lineCount } onChange: { changed.fulfill() }
        doc.setTextWithoutUndo("let a = 1;\n// new\n")
        wait(for: [changed], timeout: 1)
        XCTAssertEqual(doc.characterCount, 18)
        XCTAssertEqual(doc.lineCount, 3)
    }

    /// Going back to the saved text leaves nothing to save, but any real difference does.
    func testModifiedStateFollowsTheSavedText() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rx-dirty-\(UUID().uuidString).rs")
        try "// caf\u{e9}\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let doc = EditorDocument(url: url, workspace: nil)
        _ = doc.makeEditorView()
        let tv = try XCTUnwrap(doc.textView)
        // Edits are noted on the next turn of the main queue.
        func isDirty() -> Bool { doc.controller.flush(); return doc.isDirty }
        XCTAssertFalse(isDirty(), "just opened")

        // An input method starts composing a character, then it's cancelled.
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.setMarkedText("\u{3105}", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(isDirty())
        tv.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.unmarkText()
        XCTAssertEqual(doc.text, "// caf\u{e9}\n")
        XCTAssertFalse(isDirty(), "cancelled input")

        // Undo and redo.
        tv.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(isDirty())
        doc.undoManager.undo()
        XCTAssertEqual(doc.text, "// caf\u{e9}\n")
        XCTAssertFalse(isDirty(), "undone")
        doc.undoManager.redo()
        XCTAssertTrue(isDirty())

        // Undoing past a save is a change too.
        try doc.save()
        XCTAssertFalse(isDirty())
        doc.undoManager.undo()
        XCTAssertTrue(isDirty())
        try doc.save()

        // Text that only looks the same still has different bytes to save.
        tv.insertText("e\u{301}", replacementRange: (doc.text as NSString).range(of: "\u{e9}", options: .literal))
        XCTAssertTrue(isDirty())
        try doc.save()
        XCTAssertEqual(try Data(contentsOf: url), Data("// cafe\u{301}\n".utf8))
    }

    /// An outside change that only looks the same must be loaded, or the next save would undo it.
    func testReloadingNoticesTextThatOnlyLooksTheSame() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rx-exact-\(UUID().uuidString).rs")
        try "// caf\u{e9}\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let doc = EditorDocument(url: url, workspace: nil)
        let outside = Data("// cafe\u{301}\n".utf8)
        try outside.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))        // URLs cache file dates until then
        doc.reloadIfChangedOnDisk()
        XCTAssertEqual(Data(doc.text.utf8), outside)
        try doc.save()
        XCTAssertEqual(try Data(contentsOf: url), outside)
    }
}

import XCTest
@testable import RustXcode

/// End-to-end test against a real rust-analyzer. Opt in with RX_INTEGRATION=1.
@MainActor
final class LanguageServiceIntegrationTests: XCTestCase {
    func testHoverDefinitionCompletion() async throws {
        guard ProcessInfo.processInfo.environment["RX_INTEGRATION"] == "1" else {
            throw XCTSkip("Set RX_INTEGRATION=1 to run against rust-analyzer")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-lsp-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try """
        [package]
        name = "lsp_probe"
        version = "0.1.0"
        edition = "2021"

        [dependencies]
        """.write(to: dir.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        let source = """
        /// A point in space.
        pub struct Point { pub x: f64 }

        impl Point {
            pub fn distance_to_origin(&self) -> f64 { self.x.abs() }
        }

        fn main() {
            let a = Point { x: 1.0 };
            a.dis
        }
        """
        let mainURL = dir.appendingPathComponent("src/main.rs")
        try source.write(to: mainURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        let service = LanguageService(root: dir)
        service.start()
        try await waitUntil(timeout: 60) { service.state == .indexing || service.state == .ready }

        let doc = EditorDocument(url: mainURL, workspace: nil)
        service.didOpen(doc)
        try await waitUntil(timeout: 180) { service.quiescent }

        let ns = doc.nsText
        // Hover on the `Point` usage shows its declaration and doc comment.
        let usage = ns.range(of: "Point {", options: .backwards).location
        let hover = await service.hover(doc, offset: usage + 1)
        XCTAssertNotNil(hover)
        XCTAssertTrue(hover?.contains("struct Point") == true, hover ?? "nil")
        XCTAssertTrue(hover?.contains("A point in space") == true, hover ?? "nil")

        // Jump to definition lands on the struct declaration line.
        let defs = await service.definition(doc, offset: usage + 1)
        XCTAssertEqual(defs.first?.url, mainURL.canonical)
        XCTAssertEqual(defs.first?.range["start"]["line"].int, 1)

        // Completion after `a.dis` offers the method as a snippet with placeholders.
        let caret = NSMaxRange(ns.range(of: "a.dis"))
        let result = await service.completion(doc, offset: caret, trigger: nil)
        let item = result?.items.first { $0.label.hasPrefix("distance_to_origin") }
        XCTAssertNotNil(item, "items: \(result?.items.prefix(10).map(\.label) ?? [])")

        // Edit All in Scope: every occurrence of `a` inside main.
        let aDecl = ns.range(of: "let a").location + 4
        let highlights = await service.documentHighlights(doc, offset: aDecl)
        XCTAssertEqual(highlights.count, 2, "\(highlights)")

        // Refactor > Rename across the file.
        let rename = await service.rename(doc, offset: ns.range(of: "struct Point").location + 7, newName: "Vec2")
        let edits = rename?["changes"].object?.values.first?.array ?? rename?["documentChanges"][0]["edits"].array ?? []
        XCTAssertGreaterThanOrEqual(edits.count, 3, "declaration, impl and usage")

        // Format File (rustfmt through rust-analyzer).
        let messy = "fn   main( ){let x=1;}\n"
        let fmtURL = dir.appendingPathComponent("src/fmt.rs")
        try messy.write(to: fmtURL, atomically: true, encoding: .utf8)
        let fmtDoc = EditorDocument(url: fmtURL, workspace: nil)
        service.didOpen(fmtDoc)
        let formatting = await service.formatting(fmtDoc) ?? []
        XCTAssertFalse(formatting.isEmpty)
        fmtDoc.apply(formatting)
        XCTAssertEqual(fmtDoc.text, "fn main() {\n    let x = 1;\n}\n")

        // Semantic highlighting reaches the editor's token kinds.
        XCTAssertEqual(LanguageService.mapSemantic(type: "struct", modifiers: ["library"]), .otherType)
        XCTAssertEqual(LanguageService.mapSemantic(type: "method", modifiers: []), .projectFunction)

        service.stop()
    }

    /// Compiler diagnostics and fixes describe the saved file; they must follow unsaved edits.
    func testCompilerWarningsAndFixesFollowUnsavedEdits() async throws {
        guard ProcessInfo.processInfo.environment["RX_INTEGRATION"] == "1" else {
            throw XCTSkip("Set RX_INTEGRATION=1 to run against rust-analyzer")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-fix-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "[package]\nname = \"fix_probe\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"
            .write(to: dir.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        let mainURL = dir.appendingPathComponent("src/main.rs").canonical
        try "// probe\n\nfn main() {\n    let mut square = 4;\n    println!(\"{square}\");\n}\n".write(to: mainURL, atomically: true, encoding: .utf8)

        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        _ = doc.makeEditorView()
        ws.lsp.start()
        defer { ws.lsp.stop() }
        try await waitUntil(timeout: 180) { ws.lsp.quiescent }
        func warning() -> Issue? { ws.issues.issues(for: mainURL).first { $0.code == "unused_mut" } }
        func fixes() async -> [JSON] {
            guard let line = warning()?.line else { return [] }
            let all = await ws.lsp.codeActions(doc, range: doc.lineIndex.contentRange(ofLine: line, in: doc.nsText))
            return all.filter { ($0["title"].string ?? "").contains("`mut`") && !$0["edit"].isNull }
        }
        func startLines(_ actions: [JSON], compiler: Bool) -> [Int?] {
            actions.filter { $0["isPreferred"].isNull != compiler }
                .map { action in
                    let edits = action["edit"]["changes"].object?.values.first?.array ?? action["edit"]["documentChanges"][0]["edits"].array
                    return edits?.first?["range"]["start"]["line"].int
                }
        }
        try await waitUntil(timeout: 120) { warning() != nil }
        XCTAssertEqual(warning()?.line, 3)
        var available = await fixes()
        for _ in 0..<40 where startLines(available, compiler: true).isEmpty {
            try await Task.sleep(for: .milliseconds(250))
            available = await fixes()
        }
        XCTAssertEqual(startLines(available, compiler: true), [3])
        XCTAssertEqual(startLines(available, compiler: false), [3])      // rust-analyzer's own fix

        // An incomplete function above makes rust-analyzer publish again, with the old positions.
        doc.textView?.insertText("fn <#name#>() {\n    let\n}\n", replacementRange: NSRange(location: doc.offset(line: 1, column: 0), length: 0))
        try await waitUntil(timeout: 60) { ws.issues.issues(for: mainURL).contains { $0.severity == .error } }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(warning()?.line, 6)
        available = await fixes()
        XCTAssertEqual(startLines(available, compiler: true), [6])
        // rust-analyzer's is for the current text already, so it must never be moved again.
        XCTAssertTrue(startLines(available, compiler: false).allSatisfy { $0 == 6 })
        let fix = try XCTUnwrap(available.first { !$0["isPreferred"].isNull })
        ws.applyWorkspaceEdit(fix["edit"], service: ws.lsp)
        XCTAssertTrue(doc.text.contains("}\n\nfn main() {\n    let square = 4;\n"), doc.text)

        // The same fix must not be offered for code that's already fixed.
        available = await fixes()
        XCTAssertEqual(available.count, 0)
    }

    /// After another program changes a file, the old check's fixes have the wrong positions.
    func testCompilerFixesAreCheckedAgainAfterOutsideChanges() async throws {
        guard ProcessInfo.processInfo.environment["RX_INTEGRATION"] == "1" else {
            throw XCTSkip("Set RX_INTEGRATION=1 to run against rust-analyzer")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-outside-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "[package]\nname = \"outside_probe\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"
            .write(to: dir.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        let mainURL = dir.appendingPathComponent("src/main.rs").canonical
        let otherURL = dir.appendingPathComponent("src/other.rs").canonical
        let main = "mod other;\n\nfn main() {\n    let mut square = other::four();\n    println!(\"{square}\");\n}\n"
        let other = "pub fn four() -> u32 {\n    let mut value = 4;\n    value\n}\n"
        try main.write(to: mainURL, atomically: true, encoding: .utf8)
        try other.write(to: otherURL, atomically: true, encoding: .utf8)

        let ws = Workspace(root: dir)
        let doc = try XCTUnwrap(ws.openFile(mainURL, permanent: true))
        ws.lsp.start()
        defer { ws.lsp.stop() }
        try await waitUntil(timeout: 180) { ws.lsp.quiescent }
        func compilerFixLines(_ doc: EditorDocument, at line: Int) async -> [Int?] {
            let all = await ws.lsp.codeActions(doc, range: doc.lineIndex.contentRange(ofLine: line, in: doc.nsText))
            return all.filter { ($0["title"].string ?? "").contains("`mut`") && !$0["isPreferred"].isNull && $0["data"].isNull }
                .map { $0["edit"]["changes"].object?.values.first?.array?.first?["range"]["start"]["line"].int }
        }
        func waitForFix(_ doc: EditorDocument, at line: Int) async throws {
            for _ in 0..<240 {
                if await compilerFixLines(doc, at: line) == [line] { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("no compiler fix on line \(line)")
        }
        try await waitForFix(doc, at: 3)

        // An open file: line 3 is now other code, and the warning is on line 5.
        try await Task.sleep(for: .milliseconds(20))
        try main.replacingOccurrences(of: "fn main", with: "const A: u32 = 1;\nconst B: u32 = A;\nfn main").write(to: mainURL, atomically: true, encoding: .utf8)
        doc.reloadIfChangedOnDisk()
        XCTAssertTrue(doc.text.contains("const B"))
        let stale = await compilerFixLines(doc, at: 3)
        XCTAssertEqual(stale, [], "a fix from before the change")
        try await waitForFix(doc, at: 5)

        // A file that's only opened after it changed.
        try await Task.sleep(for: .seconds(1))
        try ("// 1\n// 2\n" + other).write(to: otherURL, atomically: true, encoding: .utf8)
        ws.lsp.didChangeWatchedFiles([otherURL])
        let otherDoc = try XCTUnwrap(ws.openFile(otherURL, permanent: true))
        let staleInOther = await compilerFixLines(otherDoc, at: 1)
        XCTAssertEqual(staleInOther, [], "a fix from before the change")
        try await waitForFix(otherDoc, at: 3)
    }

    /// Renaming a module makes rust-analyzer rename its file too; the project must still compile.
    func testRenamingAModuleRenamesItsFile() async throws {
        guard ProcessInfo.processInfo.environment["RX_INTEGRATION"] == "1" else {
            throw XCTSkip("Set RX_INTEGRATION=1 to run against rust-analyzer")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-mod-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "[package]\nname = \"mod_probe\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"
            .write(to: dir.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        let main = dir.appendingPathComponent("src/main.rs").canonical
        let old = dir.appendingPathComponent("src/shapes.rs").canonical
        let new = dir.appendingPathComponent("src/figures.rs").canonical
        try "mod shapes;\n\nfn main() {\n    println!(\"{}\", shapes::area());\n}\n".write(to: main, atomically: true, encoding: .utf8)
        try "pub fn area() -> u32 { 4 }\n".write(to: old, atomically: true, encoding: .utf8)

        let ws = Workspace(root: dir)
        ws.resolveSaveFailure = { _, error in XCTFail("\(error)"); return .cancel }
        ws.lsp.start()
        defer { ws.lsp.stop() }
        try await waitUntil(timeout: 60) { ws.lsp.state == .indexing || ws.lsp.state == .ready }
        let doc = try XCTUnwrap(ws.openFile(main, permanent: true))
        let oldDoc = try XCTUnwrap(ws.openFile(old, permanent: true))
        ws.lsp.didOpen(doc)
        ws.lsp.didOpen(oldDoc)
        try await waitUntil(timeout: 180) { ws.lsp.quiescent }

        let edit = await ws.lsp.rename(doc, offset: doc.nsText.range(of: "shapes").location, newName: "figures")
        ws.applyWorkspaceEdit(try XCTUnwrap(edit, "rust-analyzer refused the rename"), service: ws.lsp)
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.path), "\(String(describing: edit))")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertEqual(oldDoc.url, new, "the open tab follows the file")
        XCTAssertEqual(doc.text, "mod figures;\n\nfn main() {\n    println!(\"{}\", figures::area());\n}\n")
        XCTAssertTrue(ws.saveAll())
        let check = await ProcessRunner.capture(try XCTUnwrap(ShellEnvironment.which("cargo")), ["check", "--quiet"], in: dir, timeout: 120)
        XCTAssertEqual(check.status, 0, check.stderr)
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out"); return }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}

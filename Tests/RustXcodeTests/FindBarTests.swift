import XCTest
@testable import RustXcode

@MainActor
final class FindBarTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-find-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: tempDir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try "let point = Point::new();\nlet pointer = point.clone();\n// point\n".write(to: tempDir.appendingPathComponent("src/main.rs"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: tempDir) }

    func testFindReplaceInEditor() throws {
        let ws = Workspace(root: tempDir)
        let doc = try XCTUnwrap(ws.openFile(tempDir.appendingPathComponent("src/main.rs"), permanent: true))
        let tv = try XCTUnwrap(doc.textView)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        ws.showFindBar(replace: false)
        let bar = ws.findBar
        XCTAssertTrue(bar.isVisible)
        bar.query = "point"
        XCTAssertEqual(bar.matches.count, 5)                       // case-insensitive: Point, point, pointer, point, point
        bar.ignoreCase = false
        XCTAssertEqual(bar.matches.count, 4)
        bar.matching = .matchingWord
        XCTAssertEqual(bar.matches.count, 3)
        XCTAssertEqual(bar.statusText, "1 of 3")
        bar.next()
        XCTAssertEqual(tv.selectedRange(), bar.matches[0])
        bar.next()
        XCTAssertEqual(tv.selectedRange(), bar.matches[1])
        XCTAssertEqual(bar.statusText, "2 of 3")
        bar.previous()
        XCTAssertEqual(tv.selectedRange(), bar.matches[0])

        bar.mode = .replace
        bar.replacement = "pt"
        bar.replaceCurrent()
        XCTAssertEqual(doc.text, "let pt = Point::new();\nlet pointer = point.clone();\n// point\n")
        XCTAssertEqual(bar.matches.count, 2)
        bar.replaceAll()
        XCTAssertEqual(doc.text, "let pt = Point::new();\nlet pointer = pt.clone();\n// pt\n")
        XCTAssertEqual(bar.statusText, "No matches")
        // Undo restores the replaced text (tests run without an event loop, so the
        // undo manager may also fold the earlier single replacement into the same group).
        doc.undoManager.undo()
        XCTAssertTrue(doc.text.contains("let pointer = point.clone();\n// point\n"))

        // Regular expressions with capture groups.
        bar.useRegex = true
        bar.query = "let (\\w+)"
        bar.replacement = "var $1"
        bar.replaceAll()
        XCTAssertTrue(doc.text.hasPrefix("var p"))
        XCTAssertTrue(doc.text.contains("\nvar pointer = point.clone();\n// point\n"))
        XCTAssertFalse(doc.text.contains("let "))

        bar.hide()
        XCTAssertFalse(bar.isVisible)
    }

    func testUseSelectionForFind() throws {
        let ws = Workspace(root: tempDir)
        let doc = try XCTUnwrap(ws.openFile(tempDir.appendingPathComponent("src/main.rs"), permanent: true))
        doc.textView?.setSelectedRange(NSRange(location: 4, length: 5))
        ws.findBar.useSelection()
        XCTAssertEqual(ws.findBar.query, "point")
        ws.showFindBar(replace: true)
        XCTAssertEqual(ws.findBar.mode, .replace)
        XCTAssertEqual(ws.findBar.query, "point")
    }
}

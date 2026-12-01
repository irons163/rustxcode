import XCTest
import AppKit
@testable import RustXcode

@MainActor
final class FoldingTests: XCTestCase {
    private var tempDir: URL!
    private var documents: [EditorDocument] = []   // views hold documents weakly

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-fold-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        AppSettings.shared.wrapLines = true
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private let source = """
    fn main() {
        let a = 1;
        let b = 2;
    }
    fn other() {}
    impl Thing {
        fn method(&self) {
            work();
        }
    }
    /* a
       comment */
    """

    private func makeDocument(_ text: String) throws -> (EditorDocument, CodeTextView) {
        let url = tempDir.appendingPathComponent("main.rs")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let doc = EditorDocument(url: url, workspace: nil)
        documents.append(doc)
        let view = doc.makeEditorView()
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        view.layoutSubtreeIfNeeded()
        return (doc, view.textView)
    }

    private func lineTop(_ tv: CodeTextView, _ line: Int) -> CGFloat {
        let lm = tv.layoutManager!
        lm.ensureLayout(for: tv.textContainer!)
        let g = lm.glyphIndexForCharacter(at: tv.lineIndex.lineStart(line))
        return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minY
    }

    func testFoldBlocksAreFound() throws {
        let (doc, _) = try makeDocument(source)
        let blocks = doc.foldBlocks
        XCTAssertEqual(blocks.filter { $0.kind == .braces }.map(\.startLine), [0, 5, 6])
        XCTAssertEqual(blocks.filter { $0.kind == .comment }.map(\.startLine), [10])
        XCTAssertEqual(blocks.filter(\.isFunctionBody).map(\.startLine), [0, 6])
    }

    func testFoldHidesLinesAndCollapsesLayout() throws {
        let (_, tv) = try makeDocument(source)
        let before = lineTop(tv, 4)
        let lineHeight = lineTop(tv, 1) - lineTop(tv, 0)
        tv.setSelectedRange(NSRange(location: tv.nsText.range(of: "let a").location, length: 0))
        tv.foldCurrentBlock(nil)
        let lm = tv.codeLayout!
        XCTAssertEqual(lm.folds.count, 1)
        XCTAssertEqual(tv.nsText.substring(with: lm.folds[0]), "\n    let a = 1;\n    let b = 2;\n")
        XCTAssertTrue(tv.isLineHidden(1))
        XCTAssertTrue(tv.isLineHidden(2))
        XCTAssertTrue(tv.isLineHidden(3))
        XCTAssertFalse(tv.isLineHidden(0))
        XCTAssertFalse(tv.isLineHidden(4))
        XCTAssertNil(tv.lineRect(2))
        // `fn other` now sits right below the folded `fn main() {⋯}` line.
        XCTAssertEqual(lineTop(tv, 4), lineTop(tv, 0) + lineHeight, accuracy: 0.5)
        XCTAssertLessThan(lineTop(tv, 4), before)
        // The caret was moved out of the hidden text.
        XCTAssertFalse(tv.selectedRange().location > lm.folds[0].location && tv.selectedRange().location < NSMaxRange(lm.folds[0]))

        tv.unfoldAllBlocks(nil)
        XCTAssertTrue(lm.folds.isEmpty)
        XCTAssertEqual(lineTop(tv, 4), before, accuracy: 0.5)
    }

    func testCaretSkipsOverFold() throws {
        let (_, tv) = try makeDocument(source)
        tv.toggleFold(atLine: 0)
        let fold = tv.codeLayout!.folds[0]
        tv.setSelectedRange(NSRange(location: fold.location, length: 0))
        tv.setSelectedRange(NSRange(location: fold.location + 1, length: 0))   // moving right
        XCTAssertEqual(tv.selectedRange().location, NSMaxRange(fold))
        tv.setSelectedRange(NSRange(location: NSMaxRange(fold) - 1, length: 0)) // moving left
        XCTAssertEqual(tv.selectedRange().location, fold.location)
        XCTAssertEqual(tv.codeLayout!.folds.count, 1)
    }

    func testFoldFollowsEditsAndEditsInsideUnfold() throws {
        let (doc, tv) = try makeDocument(source)
        tv.toggleFold(atLine: 5)   // impl Thing { … }
        let lm = tv.codeLayout!
        let original = lm.folds[0]
        // Typing above the fold shifts it.
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.insertText("// hi\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        doc.controller.flush()
        XCTAssertEqual(lm.folds.first?.location, original.location + 6)
        XCTAssertEqual(lm.folds.first?.length, original.length)
        // Replacing text that overlaps the fold removes it.
        let inside = NSRange(location: lm.folds[0].location + 5, length: 3)
        tv.replace(inside, with: "")
        doc.controller.flush()
        XCTAssertTrue(lm.folds.isEmpty)
    }

    func testFoldMethodsAndFunctionsAndComments() throws {
        let (_, tv) = try makeDocument(source)
        tv.foldMethodsAndFunctions(nil)
        let lm = tv.codeLayout!
        XCTAssertEqual(lm.folds.count, 2)           // main and method (not impl)
        tv.foldCommentBlocks(nil)
        XCTAssertEqual(lm.folds.count, 3)
        // Folding the impl absorbs the nested method fold.
        let methodFold = lm.folds[1]
        tv.toggleFold(atLine: 5)
        XCTAssertEqual(lm.folds.count, 3)
        XCTAssertFalse(lm.folds.contains(methodFold))
        XCTAssertTrue(lm.folds.contains { $0.location < methodFold.location && NSMaxRange($0) > NSMaxRange(methodFold) })
        // Navigating into folded code unfolds it.
        let target = tv.nsText.range(of: "let b")
        tv.scrollToCenter(target)
        XCTAssertNil(lm.fold(containing: target.location))
    }
}

@MainActor
final class SplitEditorTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-split-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: tempDir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try "fn main() {\n    println!(\"hi\");\n}\n".write(to: tempDir.appendingPathComponent("src/main.rs"), atomically: true, encoding: .utf8)
        try "pub fn lib() {}\n".write(to: tempDir.appendingPathComponent("src/lib.rs"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testTwoViewsShareOneDocument() throws {
        let doc = EditorDocument(url: tempDir.appendingPathComponent("src/main.rs"), workspace: nil)
        let a = UUID(), b = UUID()
        let left = doc.makeEditorView(pane: a)
        let right = doc.makeEditorView(pane: b)
        XCTAssertFalse(left.textView === right.textView)
        XCTAssertEqual(doc.storage.layoutManagers.count, 2)

        doc.activate(pane: a)
        left.textView.setSelectedRange(NSRange(location: 0, length: 0))
        left.textView.insertText("// top\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        doc.controller.flush()
        XCTAssertTrue(right.textView.string.hasPrefix("// top\n"))
        XCTAssertEqual(right.textView.lineIndex.lineCount, doc.lineIndex.lineCount)

        // Folds are per view.
        left.textView.toggleFold(atLine: 1)
        XCTAssertEqual(left.textView.codeLayout?.folds.count, 1)
        XCTAssertEqual(right.textView.codeLayout?.folds.count, 0)

        // Undo works from either view (shared undo manager).
        doc.undoManager.undo()
        XCTAssertFalse(right.textView.string.hasPrefix("// top"))

        doc.removeEditorView(pane: b)
        XCTAssertEqual(doc.storage.layoutManagers.count, 1)
        XCTAssertTrue(doc.textView === left.textView)
    }

    func testWorkspacePanes() throws {
        let ws = Workspace(root: tempDir)
        let main = tempDir.appendingPathComponent("src/main.rs").canonical
        let lib = tempDir.appendingPathComponent("src/lib.rs").canonical
        ws.openFile(main, permanent: true)
        XCTAssertEqual(ws.panes.count, 1)

        ws.addEditor(axis: .horizontal)
        XCTAssertEqual(ws.panes.count, 2)
        XCTAssertEqual(ws.splitAxis, .horizontal)
        let second = ws.activePaneID
        XCTAssertEqual(ws.pane(second)?.activeTab?.content, .file(main))
        XCTAssertEqual(ws.documents[main]?.paneIDs.count, 2)

        // Opening a file goes to the focused editor only.
        ws.openFile(lib, permanent: true)
        XCTAssertEqual(ws.pane(second)?.tabs.count, 2)
        XCTAssertEqual(ws.panes[0].tabs.count, 1)

        // Closing every tab of the split editor closes it and releases its views.
        for tab in ws.pane(second)!.tabs { ws.closeTab(tab.id) }
        XCTAssertEqual(ws.panes.count, 1)
        XCTAssertNil(ws.documents[lib])
        XCTAssertEqual(ws.documents[main]?.paneIDs.count, 1)

        ws.addEditor(axis: .vertical)
        XCTAssertEqual(ws.splitAxis, .vertical)
        ws.closeEditor()
        XCTAssertEqual(ws.panes.count, 1)
        XCTAssertNotNil(ws.documents[main])
    }
}

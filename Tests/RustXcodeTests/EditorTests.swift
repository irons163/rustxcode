import XCTest
import AppKit
@testable import RustXcode

@MainActor
final class EditorTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rx-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        AppSettings.shared.useSpaces = true
        AppSettings.shared.indentWidth = 4
        AppSettings.shared.autoCloseBrackets = true
        AppSettings.shared.suggestCompletionsWhileTyping = false
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeDocument(_ text: String) throws -> (EditorDocument, CodeTextView) {
        let url = tempDir.appendingPathComponent("main.rs")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let doc = EditorDocument(url: url, workspace: nil)
        let view = doc.makeEditorView()
        return (doc, view.textView)
    }

    private func caret(_ tv: CodeTextView, at needle: String, offset: Int = 0) {
        let r = tv.nsText.range(of: needle)
        tv.setSelectedRange(NSRange(location: r.location + offset, length: 0))
    }

    func testAutoIndentBetweenBraces() throws {
        let (doc, tv) = try makeDocument("fn main() {}")
        caret(tv, at: "{}", offset: 1)
        tv.insertNewline(nil)
        XCTAssertEqual(doc.text, "fn main() {\n    \n}")
        XCTAssertEqual(tv.selectedRange().location, ("fn main() {\n    " as NSString).length)
    }

    func testAutoIndentKeepsLevel() throws {
        let (doc, tv) = try makeDocument("    let x = 1;")
        tv.setSelectedRange(NSRange(location: (doc.text as NSString).length, length: 0))
        tv.insertNewline(nil)
        XCTAssertEqual(doc.text, "    let x = 1;\n    ")
    }

    func testDocCommentContinues() throws {
        let (doc, tv) = try makeDocument("/// Adds numbers.")
        tv.setSelectedRange(NSRange(location: (doc.text as NSString).length, length: 0))
        tv.insertNewline(nil)
        XCTAssertEqual(doc.text, "/// Adds numbers.\n/// ")
    }

    func testBracketPairingAndOvertype() throws {
        let (doc, tv) = try makeDocument("")
        tv.insertText("(", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(doc.text, "()")
        tv.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.insertText(")", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(doc.text, "(a)")
        XCTAssertEqual(tv.selectedRange().location, 3)
    }

    func testDeletePair() throws {
        let (doc, tv) = try makeDocument("")
        tv.insertText("[", replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.deleteBackward(nil)
        XCTAssertEqual(doc.text, "")
    }

    func testClosingBraceOutdents() throws {
        let (doc, tv) = try makeDocument("fn f() {\n    x();\n    ")
        tv.setSelectedRange(NSRange(location: (doc.text as NSString).length, length: 0))
        tv.insertText("}", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(doc.text, "fn f() {\n    x();\n}")
    }

    func testToggleComment() throws {
        let (doc, tv) = try makeDocument("let a = 1;\nlet b = 2;\n")
        tv.setSelectedRange(NSRange(location: 0, length: (doc.text as NSString).length))
        tv.toggleComment(nil)
        XCTAssertEqual(doc.text, "//let a = 1;\n//let b = 2;\n")
        tv.setSelectedRange(NSRange(location: 0, length: (doc.text as NSString).length))
        tv.toggleComment(nil)
        XCTAssertEqual(doc.text, "let a = 1;\nlet b = 2;\n")
    }

    func testShiftRightLeft() throws {
        let (doc, tv) = try makeDocument("a\nb")
        tv.setSelectedRange(NSRange(location: 0, length: 3))
        tv.shiftRight(nil)
        XCTAssertEqual(doc.text, "    a\n    b")
        tv.setSelectedRange(NSRange(location: 0, length: (doc.text as NSString).length))
        tv.shiftLeft(nil)
        XCTAssertEqual(doc.text, "a\nb")
    }

    func testMoveLines() throws {
        let (doc, tv) = try makeDocument("one\ntwo\nthree")
        caret(tv, at: "two")
        tv.moveLineUp(nil)
        XCTAssertEqual(doc.text, "two\none\nthree")
        tv.moveLineDown(nil)
        tv.moveLineDown(nil)
        XCTAssertEqual(doc.text, "one\nthree\ntwo")
    }

    func testUndoGroupsEdits() throws {
        let (doc, tv) = try makeDocument("x")
        tv.setSelectedRange(NSRange(location: 0, length: 1))
        tv.toggleComment(nil)
        XCTAssertEqual(doc.text, "//x")
        doc.undoManager.undo()
        XCTAssertEqual(doc.text, "x")
    }

    func testPlaceholderSelectionAndTab() throws {
        let (doc, tv) = try makeDocument("foo(<#a#>, <#b#>)")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.insertTab(nil)
        XCTAssertEqual(tv.nsText.substring(with: tv.selectedRange()), "<#a#>")
        tv.insertTab(nil)
        XCTAssertEqual(tv.nsText.substring(with: tv.selectedRange()), "<#b#>")
        // Clicking inside a placeholder selects the whole token.
        tv.setSelectedRange(NSRange(location: 6, length: 0))
        XCTAssertEqual(tv.nsText.substring(with: tv.selectedRange()), "<#a#>")
        // Typing replaces it.
        tv.insertText("1", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(doc.text, "foo(1, <#b#>)")
        // Return accepts a placeholder's text.
        tv.insertTab(nil)
        tv.insertNewline(nil)
        XCTAssertEqual(doc.text, "foo(1, b)")
    }

    func testIncrementalHighlightMatchesFullHighlight() throws {
        let source = """
        fn main() {
            let s = "text";
            let n = 42;
        }
        """
        let (doc, tv) = try makeDocument(source)
        // Open a block comment that swallows the rest of the file, then close it again.
        caret(tv, at: "let s")
        tv.insertText("/* ", replacementRange: NSRange(location: NSNotFound, length: 0))
        doc.controller.flush()
        let commentColor = doc.storage.attribute(.foregroundColor, at: tv.nsText.range(of: "42").location, effectiveRange: nil) as? NSColor
        XCTAssertEqual(commentColor, EditorTheme.comment)
        let full = Lexer.tokenize(doc.nsText, language: .rust)
        XCTAssertEqual(doc.highlighter.tokens, full)
        // Remove the comment opener again; the number should be colored as a number.
        tv.setSelectedRange(tv.nsText.range(of: "/* "))
        tv.deleteBackward(nil)
        doc.controller.flush()
        let numberColor = doc.storage.attribute(.foregroundColor, at: tv.nsText.range(of: "42").location, effectiveRange: nil) as? NSColor
        XCTAssertEqual(numberColor, EditorTheme.number)
    }

    func testOutlineAndLineIndexAfterEdit() throws {
        let (doc, tv) = try makeDocument("fn a() {}\n")
        tv.setSelectedRange(NSRange(location: (doc.text as NSString).length, length: 0))
        tv.insertText("struct B;\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        doc.controller.flush()
        doc.reparseSymbols(immediately: true)
        XCTAssertEqual(doc.symbols.map(\.name), ["a", "B"])
        XCTAssertEqual(doc.lineIndex.lineCount, 3)
        XCTAssertTrue(doc.isDirty)
    }

    func testCompletionSnippetInsertion() throws {
        let (text, cursor) = Snippet.toPlaceholders("insert(${1:k}, ${2:v})$0")
        XCTAssertEqual(text, "insert(<#k#>, <#v#>)")
        XCTAssertNotNil(cursor)
    }

    func testScrollToLineKeepsGutterInset() {
        let storage = NSTextStorage(string: String(repeating: "let value = compute(alpha, beta);\n", count: 300))
        let (scroll, tv) = CodeTextView.make(storage: storage)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll
        let gutter = GutterView(textView: tv)
        scroll.verticalRulerView = gutter
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        scroll.tile()
        tv.applyWrapping(true)
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        // AppKit lays the clip view under the ruler and insets it with a negative x origin.
        let inset = scroll.contentView.bounds.origin.x
        XCTAssertEqual(inset, -gutter.ruleThickness, accuracy: 1)

        // Jumping to a far line (as the debugger does on a stop) scrolls vertically only.
        let line200 = (storage.string as NSString).range(of: "let", options: [], range: NSRange(location: 34 * 200, length: 40))
        tv.scrollToCenter(line200)
        XCTAssertGreaterThan(scroll.contentView.bounds.origin.y, 1000, "scrolled down to the line")
        XCTAssertEqual(scroll.contentView.bounds.origin.x, inset, "code must not slide under the gutter")
    }
}

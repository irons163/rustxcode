import XCTest
import AppKit
@testable import RustXcode

@MainActor
final class MultiCursorTests: XCTestCase {
    private var documents: [EditorDocument] = []

    private func makeView(_ text: String) throws -> (EditorDocument, CodeTextView) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mc-\(UUID().uuidString).rs")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let doc = EditorDocument(url: url, workspace: nil)
        documents.append(doc)
        let view = doc.makeEditorView()
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
        AppSettings.shared.autoCloseBrackets = true
        return (doc, view.textView)
    }

    private func type(_ tv: CodeTextView, _ s: String) {
        tv.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func testTypingAndDeletingAtSeveralCursors() throws {
        let (doc, tv) = try makeView("a\nb\nc\n")
        tv.setSelectedRange(NSRange(location: 1, length: 0))
        tv.addCursor(at: 3)
        tv.addCursor(at: 5)
        XCTAssertEqual(tv.allSelections.count, 3)
        type(tv, "!")
        XCTAssertEqual(doc.text, "a!\nb!\nc!\n")
        XCTAssertEqual(tv.allSelections.map(\.location), [2, 5, 8])
        tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(doc.text, "a\nb\nc\n")
        type(tv, "xy")
        XCTAssertEqual(doc.text, "axy\nbxy\ncxy\n")
        // One undo step reverts the whole multi-cursor edit.
        doc.undoManager.undo()
        XCTAssertEqual(doc.text, "a\nb\nc\n")
        // Esc collapses to one cursor.
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.addCursor(at: 2)
        tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(tv.hasMultipleCursors)
    }

    func testSelectNextOccurrenceAndReplace() throws {
        let (doc, tv) = try makeView("let foo = foo + bar(foo);")
        tv.setSelectedRange(NSRange(location: 5, length: 0))
        tv.selectNextOccurrence(nil)               // selects the word
        XCTAssertEqual(tv.nsText.substring(with: tv.selectedRange()), "foo")
        tv.selectNextOccurrence(nil)
        tv.selectNextOccurrence(nil)
        XCTAssertEqual(tv.allSelections.count, 3)
        type(tv, "value")
        XCTAssertEqual(doc.text, "let value = value + bar(value);")
    }

    func testAddCursorBelowAndMove() throws {
        let (doc, tv) = try makeView("one\ntwo\nthree\n")
        tv.setSelectedRange(NSRange(location: 1, length: 0))
        tv.addCursorBelow(nil)
        tv.addCursorBelow(nil)
        XCTAssertEqual(tv.allSelections.map(\.location), [1, 5, 9])
        tv.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:)))
        type(tv, ";")
        XCTAssertEqual(doc.text, "one;\ntwo;\nthree;\n")
        tv.doCommand(by: #selector(NSResponder.moveToBeginningOfLine(_:)))
        type(tv, "- ")
        XCTAssertEqual(doc.text, "- one;\n- two;\n- three;\n")
    }

    func testEditAllInScopeKeepsRelativeCaret() throws {
        let (doc, tv) = try makeView("fn f() {\n    let total = 1;\n    total + total\n}\nfn g() { let total = 2; }\n")
        let caret = tv.nsText.range(of: "total").location + 2   // "to|tal"
        tv.setSelectedRange(NSRange(location: caret, length: 0))
        let occurrences = tv.textualOccurrencesInScope()
        XCTAssertEqual(occurrences.count, 3)                    // only inside fn f
        tv.beginEditAll(occurrences: occurrences)
        XCTAssertTrue(tv.isEditingAllInScope)
        type(tv, "X")
        XCTAssertEqual(doc.text, "fn f() {\n    let toXtal = 1;\n    toXtal + toXtal\n}\nfn g() { let total = 2; }\n")
    }

    func testExternalEditClearsExtraCursors() throws {
        let (_, tv) = try makeView("abc")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.addCursor(at: 2)
        tv.replace(NSRange(location: 0, length: 0), with: "z")
        XCTAssertFalse(tv.hasMultipleCursors)
    }
}

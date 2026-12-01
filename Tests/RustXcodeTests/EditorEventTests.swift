import XCTest
import AppKit
@testable import RustXcode

/// Drives the editor with real NSEvents (keyboard and mouse, with modifiers) through a window,
/// so key routing (keyDown → interpretKeyEvents → insertText / doCommand) and the mouse
/// handlers are exercised the way a user's input would be, not by calling editing APIs.
@MainActor
final class EditorEventTests: XCTestCase {
    private var documents: [EditorDocument] = []
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        _ = NSApplication.shared
    }

    override func tearDown() async throws {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        documents = []
    }

    private func makeEditor(_ text: String) throws -> (EditorDocument, CodeTextView, NSWindow) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ev-\(UUID().uuidString).rs")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let doc = EditorDocument(url: url, workspace: nil)
        documents.append(doc)
        let view = doc.makeEditorView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = view
        view.frame = window.contentView!.bounds
        view.layoutSubtreeIfNeeded()
        windows.append(window)
        let tv = view.textView
        window.makeFirstResponder(tv)
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        AppSettings.shared.autoCloseBrackets = true
        return (doc, tv, window)
    }

    // MARK: Event helpers

    private func key(_ window: NSWindow, _ chars: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        window.firstResponder?.keyDown(with: event)
        // Undo groups close at the end of each event-loop pass; give every key its own, as in the app.
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }

    private func type(_ window: NSWindow, _ text: String) {
        for ch in text { key(window, String(ch), code: 0) }
    }

    /// Window coordinates of a character in the text view.
    private func point(of index: Int, in tv: CodeTextView) -> NSPoint {
        let lm = tv.layoutManager!
        let glyph = lm.glyphIndexForCharacter(at: index)
        var rect = lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tv.textContainer!)
        rect.origin.x += tv.textContainerOrigin.x
        rect.origin.y += tv.textContainerOrigin.y
        return tv.convert(NSPoint(x: rect.minX + 1, y: rect.midY), to: nil)
    }

    private func mouse(_ type: NSEvent.EventType, at p: NSPoint, _ window: NSWindow, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    // MARK: Tests

    func testControlShiftClickCursorsThenTypeDeleteAndEscape() throws {
        let (doc, tv, window) = try makeEditor("alpha\nbeta\ngamma\n")
        // Plain click on "alpha", then ⌃⇧-click after "b" and after "g".
        // NSTextView tracks the mouse until it sees a mouse-up, so queue one first.
        NSApp.postEvent(mouse(.leftMouseUp, at: point(of: 0, in: tv), window), atStart: false)
        tv.mouseDown(with: mouse(.leftMouseDown, at: point(of: 0, in: tv), window))
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.mouseDown(with: mouse(.leftMouseDown, at: point(of: 6, in: tv), window, [.control, .shift]))
        tv.mouseDown(with: mouse(.leftMouseDown, at: point(of: 11, in: tv), window, [.control, .shift]))
        XCTAssertEqual(tv.allSelections.map(\.location), [0, 6, 11])

        type(window, "> ")
        XCTAssertEqual(doc.text, "> alpha\n> beta\n> gamma\n")
        key(window, "\u{7F}", code: 51)                      // Delete
        XCTAssertEqual(doc.text, ">alpha\n>beta\n>gamma\n")
        key(window, String(UnicodeScalar(NSRightArrowFunctionKey)!), code: 124, [.numericPad, .function])
        type(window, "_")
        XCTAssertEqual(doc.text, ">a_lpha\n>b_eta\n>g_amma\n")
        doc.undoManager.undo()
        XCTAssertEqual(doc.text, ">alpha\n>beta\n>gamma\n", "one undo per multi-cursor keystroke")
        key(window, "\u{1B}", code: 53)                      // Esc
        XCTAssertFalse(tv.hasMultipleCursors)
        type(window, "!")
        XCTAssertEqual(doc.text.filter { $0 == "!" }.count, 1)
    }

    func testOptionDragMakesColumnSelection() throws {
        let (doc, tv, window) = try makeEditor("let a = 1;\nlet b = 2;\nlet c = 3;\n")
        let start = point(of: 4, in: tv)                     // before "a"
        let end = point(of: 27, in: tv)                      // after "c" two lines down
        var events = [mouse(.leftMouseDragged, at: NSPoint(x: end.x, y: (start.y + end.y) / 2), window, .option),
                      mouse(.leftMouseDragged, at: end, window, .option),
                      mouse(.leftMouseUp, at: end, window, .option)]
        tv.nextDragEvent = { events.isEmpty ? nil : events.removeFirst() }
        tv.mouseDown(with: mouse(.leftMouseDown, at: start, window, .option))
        XCTAssertEqual(tv.allSelections.count, 3, "\(tv.allSelections)")
        type(window, "v")
        XCTAssertEqual(doc.text, "let v = 1;\nlet v = 2;\nlet v = 3;\n")
    }

    func testMultiCursorDeleteAndMoveKeepEmojiWhole() throws {
        let (doc, tv, window) = try makeEditor("a👍🏽\nb👍🏽\n")
        let first = (doc.text as NSString).range(of: "\n").location
        tv.setCursors([NSRange(location: first, length: 0), NSRange(location: first * 2 + 1, length: 0)])
        key(window, String(UnicodeScalar(NSLeftArrowFunctionKey)!), code: 123, [.numericPad, .function])
        XCTAssertEqual(tv.allSelections.map(\.location), [1, first + 2])
        key(window, String(UnicodeScalar(NSRightArrowFunctionKey)!), code: 124, [.numericPad, .function])
        key(window, "\u{7F}", code: 51)
        XCTAssertEqual(doc.text, "a\nb\n")
    }

    func testMultiCursorCopyAndPaste() throws {
        let (doc, tv, _) = try makeEditor("ab\ncd\n")
        let pasteboard = NSPasteboard.withUniqueName()       // leave the user's clipboard alone
        defer { pasteboard.releaseGlobally() }
        tv.setCursors([NSRange(location: 0, length: 2), NSRange(location: 3, length: 2)])
        XCTAssertTrue(tv.copyAllSelections(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "ab\ncd")
        tv.multiPaste("x\ny")
        XCTAssertEqual(doc.text, "x\ny\n")
        tv.multiPaste("!")
        XCTAssertEqual(doc.text, "x!\ny!\n")
    }

    func testMultiCursorDeleteKeepsCursorAtDocumentStart() throws {
        let (doc, tv, window) = try makeEditor("ab\ncd\n")
        tv.setCursors([NSRange(location: 0, length: 0), NSRange(location: 4, length: 0)])
        key(window, "\u{7F}", code: 51)
        XCTAssertEqual(doc.text, "ab\nd\n")
        XCTAssertEqual(tv.allSelections.map(\.location), [0, 3])
    }

    func testArrowKeysMoveEveryCursor() throws {
        let (doc, tv, window) = try makeEditor("ab\ncd\nef\n")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.addCursor(at: 3)
        key(window, String(UnicodeScalar(NSDownArrowFunctionKey)!), code: 125, [.numericPad, .function])
        type(window, "*")
        XCTAssertEqual(doc.text, "ab\n*cd\n*ef\n")
    }

    func testTabMovesBetweenPlaceholders() throws {
        let (doc, tv, window) = try makeEditor("fn main() {\n    \n}\n")
        tv.setSelectedRange(NSRange(location: 16, length: 0))
        tv.insertSnippet("let <#name#> = <#value#>;")
        XCTAssertEqual(tv.nsText.substring(with: tv.selectedRange()), "<#name#>")
        type(window, "x")
        key(window, "\t", code: 48)                          // Tab to the next placeholder
        XCTAssertEqual(tv.nsText.substring(with: tv.selectedRange()), "<#value#>")
        type(window, "42")
        XCTAssertTrue(doc.text.contains("let x = 42;"), doc.text)
    }

    func testTypingDuringEditAllInScope() throws {
        let (doc, tv, window) = try makeEditor("fn f() {\n    let n = 1;\n    let m = n + n;\n}\n")
        // Caret after "n" in its declaration, as when invoking Edit All in Scope (⌃⌘E).
        let first = (doc.text as NSString).range(of: "n =")
        tv.setSelectedRange(NSRange(location: first.location + 1, length: 0))
        tv.beginEditAll(occurrences: tv.textualOccurrencesInScope())
        XCTAssertTrue(tv.isEditingAllInScope)
        type(window, "um")
        XCTAssertEqual(doc.text, "fn f() {\n    let num = 1;\n    let m = num + num;\n}\n")
        key(window, "\u{7F}", code: 51)                     // Delete applies to every occurrence too
        XCTAssertEqual(doc.text, "fn f() {\n    let nu = 1;\n    let m = nu + nu;\n}\n")
        key(window, "\u{1B}", code: 53)                     // Esc ends Edit All in Scope
        XCTAssertFalse(tv.isEditingAllInScope)
        type(window, "!")
        XCTAssertEqual(doc.text.filter { $0 == "!" }.count, 1)
    }

    func testBannerIsSizedForTheLineItShows() throws {
        let (_, view, _) = try makeEditor("let mut x = 1;\n")
        func annotation(_ message: String, count: Int = 1) -> LineAnnotation {
            var ann = LineAnnotation(line: 0, severity: .warning, message: message)
            ann.count = count
            return ann
        }
        let short = try XCTUnwrap(view.bannerRect(for: annotation("not mutable"))).0
        let withNote = try XCTUnwrap(view.bannerRect(for: annotation("not mutable\n`#[warn(unused_mut)]` on by default, a longer note"))).0
        XCTAssertEqual(withNote, short)
        XCTAssertEqual(CodeTextView.bannerText(for: annotation("not mutable\nnote", count: 2)), "not mutable  (2)")
    }
}

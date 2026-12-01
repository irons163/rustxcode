import AppKit

struct LineAnnotation: Equatable {
    enum Severity: Int, Comparable {
        case note = 0, warning = 1, error = 2, debug = 3
        static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }
    var line: Int          // 0-based
    var severity: Severity
    var message: String
    var count: Int = 1
    var issueID: UUID?
}

@MainActor
protocol CodeTextViewDelegate: AnyObject {
    func codeTextViewRequestCompletion(_ view: CodeTextView, explicit: Bool)
    func codeTextView(_ view: CodeTextView, jumpToDefinitionAt offset: Int)
    func codeTextView(_ view: CodeTextView, showQuickHelpAt offset: Int)
    func codeTextView(_ view: CodeTextView, didClick annotation: LineAnnotation, in rect: NSRect)
    func codeTextViewReindentRange(_ view: CodeTextView, lines: ClosedRange<Int>) -> [Int]?
}

@MainActor
protocol CompletionPresenting: AnyObject {
    var isVisible: Bool { get }
    func moveSelection(by delta: Int)
    func accept()
    func dismiss()
    func textDidChange()
    func selectionDidChange()
}

final class CodeTextView: NSTextView {
    weak var codeDelegate: CodeTextViewDelegate?
    weak var completion: CompletionPresenting?
    var language: SourceLanguage = .rust
    var lineIndex = LineIndex()
    var annotations: [LineAnnotation] = [] { didSet { if annotations != oldValue { needsDisplay = true } } }
    var debugLine: Int? { didSet { if debugLine != oldValue { needsDisplay = true } } }
    var debugMessage: String = ""
    private var hoverRange: NSRange?
    /// Supplies the document's foldable blocks (computed from lexical tokens).
    var foldBlocksProvider: (() -> [FoldBlock])?
    /// Block highlighted while hovering the folding ribbon.
    var foldHighlight: FoldBlock? { didSet { if foldHighlight != oldValue { needsDisplay = true } } }
    weak var editorContainer: EditorContainerView?
    /// Additional cursors/selections besides the text view's own selection (see MultiCursor.swift).
    var extraSelections: [NSRange] = [] { didSet { if extraSelections != oldValue { needsDisplay = true } } }
    var isEditingAllInScope = false { didSet { if isEditingAllInScope != oldValue { needsDisplay = true } } }
    var applyingMultiEdit = false
    /// Whole-line background tints (used by the comparison view).
    var lineBackgrounds: [Int: NSColor] = [:] { didSet { needsDisplay = true } }
    var codeLayout: CodeLayoutManager? { layoutManager as? CodeLayoutManager }

    var indentUnit: String {
        AppSettings.shared.useSpaces ? String(repeating: " ", count: AppSettings.shared.indentWidth) : "\t"
    }

    var nsText: NSString { (textStorage?.string ?? "") as NSString }

    // MARK: Setup

    static func make(storage: NSTextStorage) -> (NSScrollView, CodeTextView) {
        let layout = CodeLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 1000, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 4
        layout.addTextContainer(container)

        let textView = CodeTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        layout.codeView = textView
        textView.configure()

        let scroll = NSScrollView(frame: textView.frame)
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = EditorTheme.background
        scroll.documentView = textView
        scroll.contentView.postsBoundsChangedNotifications = true
        textView.applyWrapping(AppSettings.shared.wrapLines)
        return (scroll, textView)
    }

    func configure() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isEditable = true
        isSelectable = true
        // The editor uses its own Xcode-style find bar (FindBar.swift).
        usesFindBar = false
        isIncrementalSearchingEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        smartInsertDeleteEnabled = false
        usesFontPanel = false
        usesRuler = false
        drawsBackground = true
        backgroundColor = EditorTheme.background
        insertionPointColor = EditorTheme.insertionPoint
        selectedTextAttributes = [.backgroundColor: EditorTheme.selection]
        textContainerInset = NSSize(width: 4, height: 6)
        isVerticallyResizable = true
        autoresizingMask = [.width]
        minSize = NSSize(width: 0, height: 0)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        font = EditorTheme.font()
        updateTypingAttributes()
    }

    func applyWrapping(_ wrap: Bool) {
        guard let container = textContainer, let scroll = enclosingScrollView else { return }
        if wrap {
            container.widthTracksTextView = true
            isHorizontallyResizable = false
            scroll.hasHorizontalScroller = false
            frame.size.width = scroll.contentSize.width
            container.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        } else {
            container.widthTracksTextView = false
            container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            isHorizontallyResizable = true
            scroll.hasHorizontalScroller = true
        }
    }

    func updateTypingAttributes() {
        let style = NSMutableParagraphStyle()
        let f = EditorTheme.font()
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: f]).width
        style.defaultTabInterval = spaceWidth * CGFloat(AppSettings.shared.tabWidth)
        style.tabStops = []
        style.lineHeightMultiple = AppSettings.shared.lineHeight
        typingAttributes = [.font: f, .foregroundColor: EditorTheme.text, .paragraphStyle: style]
        defaultParagraphStyle = style
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
    }

    // MARK: Text helpers

    func replace(_ range: NSRange, with string: String, selecting selection: NSRange? = nil) {
        guard shouldChangeText(in: range, replacementString: string) else { return }
        textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: string, attributes: typingAttributes))
        didChangeText()
        if let selection { setSelectedRange(selection) }
    }

    private func char(at index: Int) -> UInt16? {
        let s = nsText
        guard index >= 0, index < s.length else { return nil }
        return s.character(at: index)
    }

    private func lineStartIndex(for location: Int) -> Int {
        nsText.lineRange(for: NSRange(location: location, length: 0)).location
    }

    /// Full lines covering the selection (including trailing newline).
    private func selectedLinesRange() -> NSRange {
        var sel = selectedRange()
        if sel.length > 0, let c = char(at: NSMaxRange(sel) - 1), c == 10 { sel.length -= 1 }
        return nsText.lineRange(for: sel)
    }

    // MARK: Placeholders

    func placeholderRange(containing location: Int) -> NSRange? {
        let s = nsText
        guard s.length > 0 else { return nil }
        let line = s.lineRange(for: NSRange(location: min(location, s.length), length: 0))
        let lineEnd = NSMaxRange(line)
        var search = line.location
        while search < lineEnd {
            let open = s.range(of: "<#", options: [], range: NSRange(location: search, length: lineEnd - search))
            guard open.location != NSNotFound else { return nil }
            let close = s.range(of: "#>", options: [], range: NSRange(location: open.location + 2, length: lineEnd - open.location - 2))
            guard close.location != NSNotFound else { return nil }
            let full = NSRange(location: open.location, length: NSMaxRange(close) - open.location)
            if location > full.location && location < NSMaxRange(full) { return full }
            if full.location > location { return nil }
            search = NSMaxRange(full)
        }
        return nil
    }

    private func isPlaceholder(_ range: NSRange) -> Bool {
        guard range.length >= 4 else { return false }
        let s = nsText.substring(with: range)
        return s.hasPrefix("<#") && s.hasSuffix("#>") && !s.dropFirst(2).dropLast(2).contains("#>")
    }

    @discardableResult
    func selectNextPlaceholder(backwards: Bool = false) -> Bool {
        let s = nsText
        let sel = selectedRange()
        let regex = try! NSRegularExpression(pattern: "<#.*?#>")
        let matches = regex.matches(in: s as String, range: NSRange(location: 0, length: s.length)).map(\.range)
        guard !matches.isEmpty else { return false }
        let target: NSRange?
        if backwards {
            target = matches.last(where: { NSMaxRange($0) <= sel.location && $0 != sel }) ?? matches.last
        } else {
            target = matches.first(where: { $0.location >= NSMaxRange(sel) && $0 != sel }) ?? matches.first
        }
        guard let t = target else { return false }
        setSelectedRange(t)
        scrollRangeToVisible(t)
        return true
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        var ranges = ranges
        // A caret never rests inside folded code: skip over the fold in the direction of travel.
        if ranges.count == 1, let r = ranges.first?.rangeValue, r.length == 0,
           let lm = codeLayout, let f = lm.fold(strictlyContaining: r.location) {
            let previous = selectedRange().location
            if previous <= f.location { ranges = [NSValue(range: NSRange(location: NSMaxRange(f), length: 0))] }
            else if previous >= NSMaxRange(f) { ranges = [NSValue(range: NSRange(location: f.location, length: 0))] }
            else { lm.unfold(f) }
        }
        if !stillSelecting, ranges.count == 1, let r = ranges.first?.rangeValue, r.length == 0,
           let ph = placeholderRange(containing: r.location) {
            ranges = [NSValue(range: ph)]
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting { updateTypingAttributesIfNeeded() }
    }

    private func updateTypingAttributesIfNeeded() {
        if typingAttributes[.rxPlaceholder] != nil || typingAttributes[.foregroundColor] as? NSColor != EditorTheme.text {
            updateTypingAttributes()
        }
    }

    // MARK: Key handling

    override func doCommand(by selector: Selector) {
        if hasMultipleCursors {
            completion?.dismiss()
            if handleMultiCursorCommand(selector) { return }
            clearExtraCursors()
        }
        if let c = completion, c.isVisible {
            switch selector {
            case #selector(moveUp(_:)): c.moveSelection(by: -1); return
            case #selector(moveDown(_:)): c.moveSelection(by: 1); return
            case #selector(pageUp(_:)), #selector(scrollPageUp(_:)): c.moveSelection(by: -8); return
            case #selector(pageDown(_:)), #selector(scrollPageDown(_:)): c.moveSelection(by: 8); return
            case #selector(insertNewline(_:)), #selector(insertTab(_:)): c.accept(); return
            case #selector(cancelOperation(_:)): c.dismiss(); return
            case #selector(moveLeft(_:)), #selector(moveRight(_:)), #selector(moveToBeginningOfLine(_:)),
                 #selector(moveToEndOfLine(_:)), #selector(moveToBeginningOfDocument(_:)), #selector(moveToEndOfDocument(_:)):
                c.dismiss()
            default: break
            }
        }
        super.doCommand(by: selector)
    }

    override func complete(_ sender: Any?) {
        codeDelegate?.codeTextViewRequestCompletion(self, explicit: true)
    }

    override func insertNewline(_ sender: Any?) {
        let sel = selectedRange()
        // Return on a selected placeholder accepts its contents (Xcode behavior).
        if sel.length > 0, isPlaceholder(sel) {
            let inner = nsText.substring(with: NSRange(location: sel.location + 2, length: sel.length - 4))
            replace(sel, with: inner, selecting: NSRange(location: sel.location + (inner as NSString).length, length: 0))
            return
        }
        let s = nsText
        let lineStart = lineStartIndex(for: sel.location)
        let beforeCursor = s.substring(with: NSRange(location: lineStart, length: sel.location - lineStart))
        var indent = beforeCursor.leadingWhitespace()
        let trimmedBefore = beforeCursor.trimmingCharacters(in: .whitespaces)

        var insertion = "\n"
        var cursorOffset: Int? = nil
        if language == .rust, trimmedBefore.hasPrefix("///") || trimmedBefore.hasPrefix("//!") {
            let marker = String(trimmedBefore.prefix(3))
            insertion += indent + marker + " "
        } else {
            let lastChar = trimmedBefore.last
            let nextChar = char(at: NSMaxRange(sel))
            if let lc = lastChar, "{([".contains(lc) {
                let innerIndent = indent + indentUnit
                let closer: UInt16 = lc == "{" ? 125 : lc == "(" ? 41 : 93
                if nextChar == closer {
                    insertion += innerIndent
                    cursorOffset = (insertion as NSString).length
                    insertion += "\n" + indent
                } else {
                    insertion += innerIndent
                }
            } else {
                if trimmedBefore.isEmpty && AppSettings.shared.trimTrailingWhitespace {
                    // Leave the whitespace-only line empty, like Xcode.
                    let lineRange = NSRange(location: lineStart, length: sel.location - lineStart)
                    if lineRange.length > 0 {
                        replace(NSRange(location: lineStart, length: NSMaxRange(sel) - lineStart), with: "\n" + indent,
                                selecting: NSRange(location: lineStart + 1 + (indent as NSString).length, length: 0))
                        return
                    }
                }
                indent = indent.isEmpty ? "" : indent
                insertion += indent
            }
        }
        let caret = sel.location + (cursorOffset ?? (insertion as NSString).length)
        replace(sel, with: insertion, selecting: NSRange(location: caret, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    override func insertTab(_ sender: Any?) {
        if selectNextPlaceholder() { return }
        let sel = selectedRange()
        if sel.length > 0, nsText.substring(with: sel).contains("\n") { shiftRight(nil); return }
        if AppSettings.shared.useSpaces {
            let lineStart = lineStartIndex(for: sel.location)
            let column = sel.location - lineStart
            let width = AppSettings.shared.indentWidth
            let count = width - (column % width)
            replace(sel, with: String(repeating: " ", count: count), selecting: NSRange(location: sel.location + count, length: 0))
        } else {
            super.insertTab(sender)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        if selectNextPlaceholder(backwards: true) { return }
        shiftLeft(nil)
    }

    private static let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}", "\"": "\""]

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let str = (insertString as? String) ?? (insertString as? NSAttributedString)?.string ?? ""
        if hasMultipleCursors, !hasMarkedText() {
            multiInsert(str)
            return
        }
        let sel = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        guard AppSettings.shared.autoCloseBrackets, !hasMarkedText(), str.count == 1, let ch = str.first else {
            super.insertText(insertString, replacementRange: replacementRange)
            afterTyping(str)
            return
        }
        let next = char(at: NSMaxRange(sel)).map { Character(UnicodeScalar($0) ?? " ") }
        let prev = char(at: sel.location - 1).map { Character(UnicodeScalar($0) ?? " ") }

        // Overtype an auto-inserted closer.
        if sel.length == 0, [")", "]", "}", "\""].contains(ch), next == ch {
            if ch != "\"" || prev != "\\" {
                setSelectedRange(NSRange(location: sel.location + 1, length: 0))
                afterTyping(str)
                return
            }
        }
        // Outdent a closing brace typed on a whitespace-only line.
        if ch == "}" && sel.length == 0 {
            let lineStart = lineStartIndex(for: sel.location)
            let before = nsText.substring(with: NSRange(location: lineStart, length: sel.location - lineStart))
            if !before.isEmpty, before.trimmingCharacters(in: .whitespaces).isEmpty {
                let unitLen = (indentUnit as NSString).length
                let newIndent = String(before.dropLast(min(unitLen, before.count)))
                replace(NSRange(location: lineStart, length: sel.location - lineStart), with: newIndent + "}",
                        selecting: NSRange(location: lineStart + (newIndent as NSString).length + 1, length: 0))
                afterTyping(str)
                return
            }
        }
        if let closer = Self.pairs[ch], sel.length == 0 {
            let nextIsBoundary = next == nil || next!.isWhitespace || ")]};,.".contains(next!)
            var shouldPair = nextIsBoundary
            if ch == "\"" {
                let prevIsWordish = prev.map { $0.isLetter || $0.isNumber || $0 == "\\" || $0 == "\"" } ?? false
                shouldPair = shouldPair && !prevIsWordish
            }
            if shouldPair {
                replace(sel, with: String(ch) + String(closer), selecting: NSRange(location: sel.location + 1, length: 0))
                afterTyping(str)
                return
            }
        }
        super.insertText(insertString, replacementRange: replacementRange)
        afterTyping(str)
    }

    private func afterTyping(_ str: String) {
        if hasMultipleCursors { return }
        if let c = completion, c.isVisible {
            c.textDidChange()
            return
        }
        guard AppSettings.shared.suggestCompletionsWhileTyping, language == .rust, let ch = str.last else { return }
        if ch.isLetter || ch == "_" || ch == "." {
            codeDelegate?.codeTextViewRequestCompletion(self, explicit: false)
        } else if ch == ":", let p = char(at: selectedRange().location - 2), p == 58 {
            codeDelegate?.codeTextViewRequestCompletion(self, explicit: false)
        }
    }

    override func copy(_ sender: Any?) {
        guard hasMultipleCursors else { super.copy(sender); return }
        copyAllSelections()
    }

    override func cut(_ sender: Any?) {
        guard hasMultipleCursors else { super.cut(sender); return }
        if copyAllSelections() { multiInsert("") }
    }

    override func paste(_ sender: Any?) {
        guard hasMultipleCursors, let text = NSPasteboard.general.string(forType: .string) else { super.paste(sender); return }
        multiPaste(text)
    }

    override func deleteBackward(_ sender: Any?) {
        if hasMultipleCursors { multiDeleteBackward(); return }
        let sel = selectedRange()
        if sel.length == 0, sel.location > 0, let p = char(at: sel.location - 1), let n = char(at: sel.location) {
            let pair: [UInt16: UInt16] = [40: 41, 91: 93, 123: 125, 34: 34]
            if pair[p] == n {
                replace(NSRange(location: sel.location - 1, length: 2), with: "", selecting: NSRange(location: sel.location - 1, length: 0))
                completion?.textDidChange()
                return
            }
        }
        super.deleteBackward(sender)
        completion?.textDidChange()
    }

    // MARK: Editor commands (Editor > Structure)

    @objc func toggleComment(_ sender: Any?) {
        guard let marker = language.lineComment else { return }
        let range = selectedLinesRange()
        let block = nsText.substring(with: range)
        var lines = block.components(separatedBy: "\n")
        let hadTrailingNewline = block.hasSuffix("\n")
        if hadTrailingNewline { lines.removeLast() }
        let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let allCommented = !nonEmpty.isEmpty && nonEmpty.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix(marker) }
        let newLines = lines.map { line -> String in
            if allCommented {
                guard let r = line.range(of: marker) else { return line }
                var result = line
                result.removeSubrange(r)
                return result
            } else {
                return line.trimmingCharacters(in: .whitespaces).isEmpty && lines.count > 1 ? line : marker + line
            }
        }
        var newBlock = newLines.joined(separator: "\n")
        if hadTrailingNewline { newBlock += "\n" }
        let oldSel = selectedRange()
        let newSel: NSRange
        if oldSel.length == 0 {
            let delta = (newBlock as NSString).length - range.length
            newSel = NSRange(location: max(range.location, oldSel.location + delta), length: 0)
        } else {
            newSel = NSRange(location: range.location, length: (newBlock as NSString).length - (hadTrailingNewline ? 1 : 0))
        }
        replace(range, with: newBlock, selecting: newSel)
    }

    @objc func shiftRight(_ sender: Any?) {
        transformSelectedLines { self.indentUnit + $0 }
    }

    @objc func shiftLeft(_ sender: Any?) {
        let width = AppSettings.shared.indentWidth
        transformSelectedLines { line in
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            let spaces = line.prefix(while: { $0 == " " }).count
            return String(line.dropFirst(min(spaces, width)))
        }
    }

    private func transformSelectedLines(_ transform: (String) -> String) {
        let range = selectedLinesRange()
        let block = nsText.substring(with: range)
        var lines = block.components(separatedBy: "\n")
        let trailing = block.hasSuffix("\n")
        if trailing { lines.removeLast() }
        let newLines = lines.map { $0.isEmpty ? $0 : transform($0) }
        var newBlock = newLines.joined(separator: "\n")
        if trailing { newBlock += "\n" }
        let sel = selectedRange()
        if sel.length == 0, lines.count == 1 {
            let delta = (newBlock as NSString).length - range.length
            replace(range, with: newBlock, selecting: NSRange(location: max(range.location, sel.location + delta), length: 0))
        } else {
            replace(range, with: newBlock, selecting: NSRange(location: range.location, length: (newBlock as NSString).length - (trailing ? 1 : 0)))
        }
    }

    @objc func moveLineUp(_ sender: Any?) {
        let s = nsText
        let block = selectedLinesRange()
        guard block.location > 0 else { return }
        let prev = s.lineRange(for: NSRange(location: block.location - 1, length: 0))
        var blockStr = s.substring(with: block)
        var prevStr = s.substring(with: prev)
        if !blockStr.hasSuffix("\n") { blockStr += "\n"; prevStr = String(prevStr.dropLast()) }
        let sel = selectedRange()
        let combined = NSRange(location: prev.location, length: NSMaxRange(block) - prev.location)
        replace(combined, with: blockStr + prevStr, selecting: NSRange(location: sel.location - prev.length, length: sel.length))
        scrollRangeToVisible(selectedRange())
    }

    @objc func moveLineDown(_ sender: Any?) {
        let s = nsText
        let block = selectedLinesRange()
        guard NSMaxRange(block) < s.length else { return }
        let next = s.lineRange(for: NSRange(location: NSMaxRange(block), length: 0))
        var blockStr = s.substring(with: block)
        var nextStr = s.substring(with: next)
        if !nextStr.hasSuffix("\n") { nextStr += "\n"; blockStr = String(blockStr.dropLast()) }
        let sel = selectedRange()
        let combined = NSRange(location: block.location, length: NSMaxRange(next) - block.location)
        replace(combined, with: nextStr + blockStr, selecting: NSRange(location: sel.location + (nextStr as NSString).length, length: sel.length))
        scrollRangeToVisible(selectedRange())
    }

    @objc func duplicateSelection(_ sender: Any?) {
        let sel = selectedRange()
        if sel.length == 0 {
            let line = nsText.lineRange(for: sel)
            var str = nsText.substring(with: line)
            if !str.hasSuffix("\n") { str = "\n" + str }
            let insertAt = NSMaxRange(line)
            replace(NSRange(location: insertAt, length: 0), with: str,
                    selecting: NSRange(location: sel.location + (str as NSString).length, length: 0))
        } else {
            let str = nsText.substring(with: sel)
            replace(NSRange(location: NSMaxRange(sel), length: 0), with: str,
                    selecting: NSRange(location: NSMaxRange(sel), length: sel.length))
        }
    }

    @objc func reindentSelection(_ sender: Any?) {
        let range = selectedLinesRange()
        let firstLine = lineIndex.line(at: range.location)
        let lastLine = max(firstLine, lineIndex.line(at: max(range.location, NSMaxRange(range) - 1)))
        guard let depths = codeDelegate?.codeTextViewReindentRange(self, lines: firstLine...lastLine) else { return }
        let block = nsText.substring(with: range)
        var lines = block.components(separatedBy: "\n")
        let trailing = block.hasSuffix("\n")
        if trailing { lines.removeLast() }
        let newLines = lines.enumerated().map { idx, line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, idx < depths.count else { return trimmed }
            return String(repeating: indentUnit, count: max(0, depths[idx])) + trimmed
        }
        var newBlock = newLines.joined(separator: "\n")
        if trailing { newBlock += "\n" }
        replace(range, with: newBlock, selecting: NSRange(location: range.location, length: (newBlock as NSString).length - (trailing ? 1 : 0)))
    }

    @objc func selectNextPlaceholderAction(_ sender: Any?) { selectNextPlaceholder() }

    // MARK: Code folding (Editor > Code Folding)

    func isLineHidden(_ line: Int) -> Bool {
        guard let lm = codeLayout, !lm.folds.isEmpty else { return false }
        return lm.isLineHidden(startingAt: lineIndex.lineStart(line))
    }

    private var foldBlocks: [FoldBlock] { foldBlocksProvider?() ?? [] }

    /// Fold the block at a gutter line, or unfold it if it's already folded.
    func toggleFold(atLine line: Int) {
        guard let lm = codeLayout else { return }
        let lineRange = lineIndex.fullRange(ofLine: line)
        if let f = lm.folds.first(where: { NSLocationInRange($0.location, lineRange) || $0.location == NSMaxRange(lineRange) - 1 }) {
            lm.unfold(f)
            return
        }
        guard let block = FoldingAnalyzer.block(atLine: line, in: foldBlocks) else { NSSound.beep(); return }
        foldBlock(block)
    }

    private func foldBlock(_ block: FoldBlock) {
        guard let lm = codeLayout else { return }
        lm.fold(block.foldRange)
        // Keep the caret visible: move it out of the folded text.
        let sel = selectedRange()
        if sel.location > block.foldRange.location && sel.location < NSMaxRange(block.foldRange) {
            setSelectedRange(NSRange(location: block.range.location + 1, length: 0))
        }
    }

    @objc func foldCurrentBlock(_ sender: Any?) {
        let caret = selectedRange().location
        guard let block = FoldingAnalyzer.block(containing: caret, in: foldBlocks)
                ?? FoldingAnalyzer.block(atLine: lineIndex.line(at: caret), in: foldBlocks) else { NSSound.beep(); return }
        foldBlock(block)
    }

    @objc func unfoldCurrentBlock(_ sender: Any?) {
        guard let lm = codeLayout else { return }
        let caret = selectedRange().location
        let line = lineIndex.fullRange(ofLine: lineIndex.line(at: caret))
        if let f = lm.folds.first(where: { NSLocationInRange($0.location, line) || NSLocationInRange(caret, $0) }) {
            lm.unfold(f)
        } else {
            NSSound.beep()
        }
    }

    @objc func foldMethodsAndFunctions(_ sender: Any?) {
        // Fold the outermost function bodies only.
        let fns = foldBlocks.filter(\.isFunctionBody)
        let outermost = fns.filter { b in !fns.contains { $0 != b && NSLocationInRange(b.range.location, $0.range) } }
        outermost.forEach(foldBlock)
    }

    @objc func foldCommentBlocks(_ sender: Any?) {
        foldBlocks.filter { $0.kind == .comment }.forEach(foldBlock)
    }

    @objc func unfoldAllBlocks(_ sender: Any?) {
        codeLayout?.unfoldAll()
    }
    @objc func selectPreviousPlaceholderAction(_ sender: Any?) { selectNextPlaceholder(backwards: true) }

    func goToLine(_ line: Int, column: Int = 0, select: Bool = false) {
        let l = max(0, min(line, lineIndex.lineCount - 1))
        let content = lineIndex.contentRange(ofLine: l, in: nsText)
        let target = select ? content : NSRange(location: content.location + min(column, content.length), length: 0)
        setSelectedRange(target)
        scrollToCenter(target)
    }

    func scrollToCenter(_ range: NSRange) {
        // Navigating into folded code unfolds it, like Xcode.
        codeLayout?.unfold(intersecting: range)
        guard let lm = layoutManager, let tc = textContainer, let scroll = enclosingScrollView else {
            scrollRangeToVisible(range); return
        }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        lm.ensureLayout(forGlyphRange: NSRange(location: 0, length: NSMaxRange(glyphs)))
        var rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        rect.origin.y += textContainerOrigin.y
        let visible = scroll.contentView.bounds
        if !visible.insetBy(dx: 0, dy: visible.height * 0.15).contains(NSPoint(x: visible.minX + 1, y: rect.midY)) {
            let y = max(0, rect.midY - visible.height / 2)
            // Keep the current x: with the gutter (a vertical ruler) the clip view is inset and
            // its x origin is negative, so scrolling to x = 0 would slide code under the gutter.
            scroll.contentView.scroll(to: NSPoint(x: visible.minX, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    // MARK: Mouse

    /// Supplies drag-tracking events; tests replace it because off-screen windows
    /// get unreliable coordinates from the system event queue.
    lazy var nextDragEvent: () -> NSEvent? = { [weak self] in
        self?.window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp])
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let lm = codeLayout {
            for f in lm.folds {
                if let r = lm.capsuleRect(for: f), r.insetBy(dx: -2, dy: -2).contains(point) {
                    lm.unfold(f)
                    setSelectedRange(NSRange(location: f.location, length: 0))
                    return
                }
            }
        }
        for ann in visibleAnnotations() {
            if let (rect, _) = bannerRect(for: ann), rect.contains(point) {
                codeDelegate?.codeTextView(self, didClick: ann, in: rect)
                return
            }
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.control, .shift] {
            // ⌃⇧-click adds a cursor.
            addCursor(at: characterIndexForInsertion(at: point))
            return
        }
        if flags == .option {
            // ⌥-drag makes a column selection; a plain ⌥-click shows Quick Help.
            var dragged = false
            while let next = nextDragEvent() {
                if next.type == .leftMouseUp { break }
                dragged = true
                columnSelect(from: point, to: convert(next.locationInWindow, from: nil))
                autoscroll(with: next)
            }
            if !dragged {
                let idx = characterIndexForInsertion(at: point)
                clearExtraCursors()
                setSelectedRange(NSRange(location: idx, length: 0))
                codeDelegate?.codeTextView(self, showQuickHelpAt: idx)
            }
            return
        }
        clearExtraCursors()
        if flags == .command {
            let idx = characterIndexForInsertion(at: point)
            clearHover()
            codeDelegate?.codeTextView(self, jumpToDefinitionAt: idx)
            return
        }
        completion?.dismiss()
        super.mouseDown(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self && area.userInfo?["rx"] != nil { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: ["rx": true]))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHover(event)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        updateHover(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearHover()
    }

    private func updateHover(_ event: NSEvent) {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, let window else { clearHover(); return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point) else { clearHover(); return }
        let idx = characterIndexForInsertion(at: point)
        let range = identifierRange(at: idx)
        if range != hoverRange {
            clearHover()
            if let r = range, let lm = layoutManager {
                lm.addTemporaryAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue,
                                           .underlineColor: NSColor.controlAccentColor], forCharacterRange: r)
                hoverRange = r
                NSCursor.pointingHand.set()
            }
        }
    }

    private func clearHover() {
        if let r = hoverRange, let lm = layoutManager, NSMaxRange(r) <= nsText.length {
            lm.removeTemporaryAttribute(.underlineStyle, forCharacterRange: r)
            lm.removeTemporaryAttribute(.underlineColor, forCharacterRange: r)
            NSCursor.iBeam.set()
        }
        hoverRange = nil
    }

    func identifierRange(at index: Int) -> NSRange? {
        let s = nsText
        guard s.length > 0 else { return nil }
        var start = min(index, s.length)
        var end = start
        while start > 0, isIdentChar(s.character(at: start - 1)) { start -= 1 }
        while end < s.length, isIdentChar(s.character(at: end)) { end += 1 }
        guard end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    // MARK: Drawing

    func lineRect(_ line: Int) -> NSRect? {
        guard let lm = layoutManager, let tc = textContainer, line >= 0, line < lineIndex.lineCount else { return nil }
        let length = nsText.length
        let start = lineIndex.lineStart(line)
        if codeLayout?.isLineHidden(startingAt: start) == true { return nil }
        var rect: NSRect
        if start >= length {
            rect = lm.extraLineFragmentRect
            if rect.isEmpty {
                guard length > 0 else { return nil }
                let g = lm.glyphIndexForCharacter(at: length - 1)
                rect = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            }
        } else {
            let full = lineIndex.fullRange(ofLine: line)
            let glyphs = lm.glyphRange(forCharacterRange: full, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return nil }
            let first = lm.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let last = lm.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
            rect = first.union(last)
        }
        _ = tc
        rect.origin.x = 0
        rect.size.width = bounds.width
        rect.origin.y += textContainerOrigin.y
        return rect
    }

    private func firstFragment(ofLine line: Int) -> (rect: NSRect, used: NSRect)? {
        guard let lm = layoutManager, line < lineIndex.lineCount else { return nil }
        let start = lineIndex.lineStart(line)
        guard start < nsText.length else { return nil }
        let g = lm.glyphIndexForCharacter(at: start)
        var rect = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        var used = lm.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil)
        let content = lineIndex.contentRange(ofLine: line, in: nsText)
        if content.length == 0 { used.size.width = 0 }
        rect.origin.y += textContainerOrigin.y
        used.origin.y += textContainerOrigin.y
        used.origin.x += textContainerOrigin.x
        return (rect, used)
    }

    private func visibleLineRange() -> ClosedRange<Int> {
        guard let lm = layoutManager, let tc = textContainer else { return 0...0 }
        let glyphs = lm.glyphRange(forBoundingRect: visibleRect, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let a = lineIndex.line(at: chars.location)
        let b = lineIndex.line(at: NSMaxRange(chars))
        return a...max(a, b)
    }

    private func visibleAnnotations() -> [LineAnnotation] {
        let visible = visibleLineRange()
        var result = annotations.filter { visible.contains($0.line) && !isLineHidden($0.line) }
        if let d = debugLine, visible.contains(d) {
            result.append(LineAnnotation(line: d, severity: .debug, message: debugMessage))
        }
        return result
    }

    static let bannerFont = NSFont.systemFont(ofSize: 11)

    /// Banners show one line, so they are also sized for it: rustc messages can have longer notes below.
    static func bannerText(for ann: LineAnnotation) -> String {
        let firstLine = ann.message.components(separatedBy: "\n").first ?? ann.message
        return ann.count > 1 ? "\(firstLine)  (\(ann.count))" : firstLine
    }

    func bannerRect(for ann: LineAnnotation) -> (NSRect, CGFloat)? {
        guard !ann.message.isEmpty, let (frag, used) = firstFragment(ofLine: ann.line) else { return nil }
        let textWidth = (Self.bannerText(for: ann) as NSString).size(withAttributes: [.font: Self.bannerFont]).width
        let visible = visibleRect
        let lineHeight = (font?.pointSize ?? 13) * 1.3
        let height = min(frag.height - 2, lineHeight + 2)
        let available = visible.maxX - used.maxX - 24
        let desired = textWidth + 28
        guard available >= 60 else { return nil }
        let width = min(desired, available, visible.width * 0.6)
        let rect = NSRect(x: visible.maxX - width - 6, y: frag.minY + (frag.height - height) / 2, width: width, height: height)
        return (rect, width)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        let settings = AppSettings.shared
        if settings.showPageGuide, let f = font {
            let charWidth = ("M" as NSString).size(withAttributes: [.font: f]).width
            let x = textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0) + charWidth * CGFloat(settings.pageGuideColumn)
            EditorTheme.pageGuide.setFill()
            NSRect(x: x, y: rect.minY, width: bounds.width - x, height: rect.height).fill()
        }
        if let block = foldHighlight, let top = lineRect(block.startLine) {
            let bottom = lineRect(block.endLine) ?? top
            EditorTheme.foldHighlight.setFill()
            top.union(bottom).fill(using: .sourceOver)
        }
        for (line, color) in lineBackgrounds {
            if let r = lineRect(line), r.intersects(rect) { color.setFill(); r.fill(using: .sourceOver) }
        }
        let sel = selectedRange()
        if settings.highlightCurrentLine, sel.length == 0, isEditable {
            let line = lineIndex.line(at: sel.location)
            if let r = lineRect(line), r.intersects(rect) {
                EditorTheme.currentLine.setFill()
                r.fill()
            }
        }
        var tinted = Set<Int>()
        for ann in annotations.sorted(by: { $0.severity > $1.severity }) where !tinted.contains(ann.line) {
            guard ann.severity >= .warning, let r = lineRect(ann.line), r.intersects(rect) else { continue }
            tinted.insert(ann.line)
            (ann.severity == .error ? EditorTheme.errorLine : EditorTheme.warningLine).setFill()
            r.fill(using: .sourceOver)
        }
        if let d = debugLine, let r = lineRect(d), r.intersects(rect) {
            EditorTheme.debugLine.setFill()
            r.fill(using: .sourceOver)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if hasMultipleCursors || isEditingAllInScope { drawExtraCursors(in: dirtyRect) }
        drawBanners(in: dirtyRect)
    }

    override func didChangeText() {
        super.didChangeText()
        // Edits made outside the multi-cursor machinery (undo, another editor, LSP) invalidate extra cursors.
        if !applyingMultiEdit && hasMultipleCursors { clearExtraCursors() }
    }

    private func drawBanners(in dirtyRect: NSRect) {
        var drawnLines = Set<Int>()
        let anns = visibleAnnotations().sorted { $0.severity > $1.severity }
        for ann in anns where !drawnLines.contains(ann.line) {
            guard ann.severity >= .warning, let (rect, _) = bannerRect(for: ann), rect.intersects(dirtyRect) else { continue }
            drawnLines.insert(ann.line)
            let fill: NSColor
            let iconName: String
            let iconColor: NSColor
            switch ann.severity {
            case .error: fill = EditorTheme.errorBanner; iconName = "xmark.octagon.fill"; iconColor = NSColor(hex: 0xFF3B30)
            case .warning: fill = EditorTheme.warningBanner; iconName = "exclamationmark.triangle.fill"; iconColor = NSColor(hex: 0xF5B400)
            case .debug: fill = EditorTheme.debugBanner; iconName = "arrowshape.right.fill"; iconColor = NSColor(hex: 0x30B350)
            case .note: fill = EditorTheme.warningBanner; iconName = "info.circle.fill"; iconColor = .secondaryLabelColor
            }
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let iconSize = min(rect.height - 4, 12)
            if let image = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: iconSize, weight: .semibold).applying(.init(paletteColors: [iconColor]))) {
                let iconRect = NSRect(x: rect.minX + 6, y: rect.midY - image.size.height / 2, width: image.size.width, height: image.size.height)
                image.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            let text = Self.bannerText(for: ann)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [.font: Self.bannerFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
            let textHeight = (text as NSString).size(withAttributes: attrs).height
            let textRect = NSRect(x: rect.minX + 22, y: rect.midY - textHeight / 2, width: rect.width - 28, height: textHeight)
            (text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        }
    }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        // Annotations are right-aligned to the visible rect; repaint full width.
        super.setNeedsDisplay(NSRect(x: 0, y: invalidRect.minY, width: bounds.width, height: invalidRect.height))
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        NotificationCenter.default.post(name: Self.didBecomeActive, object: self)
        return ok
    }

    static let didBecomeActive = Notification.Name("RXCodeTextViewDidBecomeActive")
}

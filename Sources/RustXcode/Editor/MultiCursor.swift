import AppKit

/// Xcode-style multiple cursors. NSTextView can't hold several empty selections, so the
/// primary cursor is the text view's selection and the others live in `extraSelections`.
/// Every edit is applied to all cursors as one undoable change.
extension CodeTextView {
    var allSelections: [NSRange] {
        ([selectedRange()] + extraSelections).sorted { $0.location < $1.location }
    }

    var hasMultipleCursors: Bool { !extraSelections.isEmpty }

    func clearExtraCursors() {
        guard !extraSelections.isEmpty || isEditingAllInScope else { return }
        extraSelections = []
        isEditingAllInScope = false
    }

    /// Set all cursors; the first becomes the text view's own selection.
    func setCursors(_ ranges: [NSRange]) {
        let length = nsText.length
        var cleaned: [NSRange] = []
        for r in ranges.sorted(by: { $0.location < $1.location }) {
            let loc = max(0, min(r.location, length))
            let clamped = NSRange(location: loc, length: max(0, min(r.length, length - loc)))
            if let last = cleaned.last, NSMaxRange(last) > clamped.location || (last.location == clamped.location && last.length == clamped.length) {
                cleaned[cleaned.count - 1] = NSUnionRange(last, clamped)
                continue
            }
            cleaned.append(clamped)
        }
        guard let first = cleaned.first else { return }
        applyingMultiEdit = true
        setSelectedRange(first)
        applyingMultiEdit = false
        extraSelections = Array(cleaned.dropFirst())
    }

    func addCursor(at location: Int) {
        let existing = allSelections
        if existing.contains(where: { $0.length == 0 && $0.location == location }) { return }
        setCursors(existing + [NSRange(location: location, length: 0)])
    }

    // MARK: Editing

    /// Replace each selection using `edit`, which returns the range to replace and its text.
    func applyToAllCursors(_ edit: (NSRange) -> (NSRange, String)?) {
        let ranges = allSelections
        var edits: [(NSRange, String)] = []
        var lastEnd = -1
        for r in ranges {
            guard let e = edit(r), e.0.location >= lastEnd, NSMaxRange(e.0) <= nsText.length else { continue }
            edits.append(e)
            lastEnd = NSMaxRange(e.0)
        }
        guard !edits.isEmpty else { return }
        guard shouldChangeText(inRanges: edits.map { NSValue(range: $0.0) }, replacementStrings: edits.map(\.1)) else { return }
        applyingMultiEdit = true
        textStorage?.beginEditing()
        for (r, s) in edits.reversed() {
            textStorage?.replaceCharacters(in: r, with: NSAttributedString(string: s, attributes: typingAttributes))
        }
        textStorage?.endEditing()
        didChangeText()
        var delta = 0
        var cursors: [NSRange] = []
        for (r, s) in edits {
            let inserted = (s as NSString).length
            cursors.append(NSRange(location: r.location + delta + inserted, length: 0))
            delta += inserted - r.length
        }
        applyingMultiEdit = false
        setCursors(cursors)
    }

    func multiInsert(_ text: String) {
        applyToAllCursors { ($0, text) }
    }

    /// Copies every non-empty selection, one per line. Returns false when nothing is selected.
    @discardableResult
    func copyAllSelections(to pasteboard: NSPasteboard = .general) -> Bool {
        let parts = allSelections.filter { $0.length > 0 }.map { nsText.substring(with: $0) }
        guard !parts.isEmpty else { NSSound.beep(); return false }
        pasteboard.clearContents()
        pasteboard.setString(parts.joined(separator: "\n"), forType: .string)
        return true
    }

    /// One pasted line per cursor when the counts match; otherwise the whole text at each cursor.
    func multiPaste(_ text: String) {
        let lines = text.components(separatedBy: "\n")
        guard lines.count == allSelections.count else { multiInsert(text); return }
        var next = 0
        applyToAllCursors { r in
            defer { next += 1 }
            return (r, lines[next])
        }
    }

    func multiDeleteBackward() {
        applyToAllCursors { r in
            if r.length > 0 { return (r, "") }
            // At an edge the edit is empty, so the cursor stays instead of disappearing.
            return (NSRange(location: previousCharacter(r.location), length: r.location - previousCharacter(r.location)), "")
        }
    }

    func multiDeleteForward() {
        applyToAllCursors { r in
            if r.length > 0 { return (r, "") }
            return (NSRange(location: r.location, length: nextCharacter(r.location) - r.location), "")
        }
    }

    // MARK: Movement

    /// Offsets of the neighbouring user-visible characters (emoji and combining marks stay whole).
    private func previousCharacter(_ location: Int) -> Int {
        location > 0 ? nsText.rangeOfComposedCharacterSequence(at: location - 1).location : 0
    }

    private func nextCharacter(_ location: Int) -> Int {
        location < nsText.length ? NSMaxRange(nsText.rangeOfComposedCharacterSequence(at: location)) : nsText.length
    }

    private func column(of location: Int) -> (line: Int, column: Int) {
        let l = lineIndex.line(at: location)
        return (l, location - lineIndex.lineStart(l))
    }

    private func location(line: Int, column: Int) -> Int {
        let l = max(0, min(line, lineIndex.lineCount - 1))
        let content = lineIndex.contentRange(ofLine: l, in: nsText)
        return content.location + min(column, content.length)
    }

    func moveAllCursors(_ transform: (NSRange) -> NSRange) {
        setCursors(allSelections.map(transform))
    }

    /// Handles editing/movement commands while several cursors are active. Returns false to fall through.
    func handleMultiCursorCommand(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline(_:)):
            multiInsert("\n")
        case #selector(insertTab(_:)):
            multiInsert(indentUnit)
        case #selector(deleteBackward(_:)):
            multiDeleteBackward()
        case #selector(deleteForward(_:)):
            multiDeleteForward()
        case #selector(moveLeft(_:)):
            moveAllCursors { $0.length > 0 ? NSRange(location: $0.location, length: 0) : NSRange(location: previousCharacter($0.location), length: 0) }
        case #selector(moveRight(_:)):
            moveAllCursors { $0.length > 0 ? NSRange(location: NSMaxRange($0), length: 0) : NSRange(location: nextCharacter($0.location), length: 0) }
        case #selector(moveUp(_:)):
            moveAllCursors { r in let p = column(of: r.location); return NSRange(location: location(line: p.line - 1, column: p.column), length: 0) }
        case #selector(moveDown(_:)):
            moveAllCursors { r in let p = column(of: NSMaxRange(r)); return NSRange(location: location(line: p.line + 1, column: p.column), length: 0) }
        case #selector(moveToBeginningOfLine(_:)), #selector(moveToLeftEndOfLine(_:)):
            moveAllCursors { NSRange(location: lineIndex.lineStart(lineIndex.line(at: $0.location)), length: 0) }
        case #selector(moveToEndOfLine(_:)), #selector(moveToRightEndOfLine(_:)):
            moveAllCursors { NSRange(location: NSMaxRange(lineIndex.contentRange(ofLine: lineIndex.line(at: $0.location), in: nsText)), length: 0) }
        case #selector(moveRightAndModifySelection(_:)):
            moveAllCursors { NSRange(location: $0.location, length: nextCharacter(NSMaxRange($0)) - $0.location) }
        case #selector(moveLeftAndModifySelection(_:)):
            moveAllCursors { $0.length > 0 ? NSRange(location: $0.location, length: max(0, previousCharacter(NSMaxRange($0)) - $0.location))
                                            : NSRange(location: previousCharacter($0.location), length: $0.location - previousCharacter($0.location)) }
        case #selector(moveWordLeft(_:)), #selector(moveWordRight(_:)):
            let forward = selector == #selector(moveWordRight(_:))
            moveAllCursors { r in NSRange(location: wordBoundary(from: forward ? NSMaxRange(r) : r.location, forward: forward), length: 0) }
        case #selector(cancelOperation(_:)):
            // Esc collapses back to a single cursor, like Xcode.
            clearExtraCursors()
        default:
            return false
        }
        return true
    }

    private func wordBoundary(from location: Int, forward: Bool) -> Int {
        let s = nsText
        var i = location
        if forward {
            while i < s.length, !isIdentChar(s.character(at: i)) { i += 1 }
            while i < s.length, isIdentChar(s.character(at: i)) { i += 1 }
        } else {
            while i > 0, !isIdentChar(s.character(at: i - 1)) { i -= 1 }
            while i > 0, isIdentChar(s.character(at: i - 1)) { i -= 1 }
        }
        return i
    }

    // MARK: Commands (Editor > Selection)

    /// ⌥⌘E: add the next occurrence of the selected text (or word at the cursor) as another selection.
    @objc func selectNextOccurrence(_ sender: Any?) { selectOccurrence(forward: true) }
    /// ⌥⇧⌘E
    @objc func selectPreviousOccurrence(_ sender: Any?) { selectOccurrence(forward: false) }

    private func selectOccurrence(forward: Bool) {
        let sel = selectedRange()
        if sel.length == 0 && extraSelections.isEmpty {
            if let word = identifierRange(at: sel.location) { setSelectedRange(word) }
            return
        }
        let s = nsText
        let needle = s.substring(with: sel.length > 0 ? sel : (allSelections.first { $0.length > 0 } ?? sel))
        guard !needle.isEmpty else { return }
        let existing = allSelections
        let anchor = forward ? (existing.map(NSMaxRange).max() ?? 0) : (existing.map(\.location).min() ?? 0)
        var found = forward
            ? s.range(of: needle, options: [], range: NSRange(location: anchor, length: s.length - anchor))
            : s.range(of: needle, options: .backwards, range: NSRange(location: 0, length: anchor))
        if found.location == NSNotFound {
            found = s.range(of: needle, options: forward ? [] : .backwards)   // wrap around
        }
        guard found.location != NSNotFound, !existing.contains(found) else { NSSound.beep(); return }
        setCursors(existing + [found])
        scrollRangeToVisible(found)
    }

    /// ⌃⇧↑ / ⌃⇧↓: add a cursor on the line above or below.
    @objc func addCursorAbove(_ sender: Any?) { addCursorVertically(-1) }
    @objc func addCursorBelow(_ sender: Any?) { addCursorVertically(1) }

    private func addCursorVertically(_ direction: Int) {
        let all = allSelections
        guard let edge = direction < 0 ? all.first : all.last else { return }
        let p = column(of: edge.location)
        let target = p.line + direction
        guard target >= 0, target < lineIndex.lineCount else { NSSound.beep(); return }
        addCursor(at: location(line: target, column: p.column))
    }

    /// ⌃⌘E: put a cursor at the same position in every occurrence of the symbol.
    func beginEditAll(occurrences: [NSRange]) {
        let caret = selectedRange().location
        guard let current = occurrences.first(where: { $0.location <= caret && caret <= NSMaxRange($0) }) ?? occurrences.first else { return }
        let offset = max(0, min(caret - current.location, current.length))
        let cursors = occurrences.map { NSRange(location: $0.location + min(offset, $0.length), length: 0) }
        // Primary cursor stays where the user is.
        let primary = NSRange(location: current.location + offset, length: 0)
        setCursors([primary] + cursors.filter { $0 != primary })
        isEditingAllInScope = occurrences.count > 1
    }

    /// Whole-word occurrences of the identifier at the caret within the innermost enclosing block.
    func textualOccurrencesInScope() -> [NSRange] {
        let caret = selectedRange().location
        guard let word = identifierRange(at: caret) else { return [] }
        let name = nsText.substring(with: word)
        let scope = FoldingAnalyzer.block(containing: caret, in: foldBlocksProvider?() ?? [])?.range ?? NSRange(location: 0, length: nsText.length)
        guard let re = try? NSRegularExpression(pattern: "\\b" + NSRegularExpression.escapedPattern(for: name) + "\\b") else { return [] }
        return re.matches(in: nsText as String, range: scope).map(\.range)
    }

    // MARK: Column selection (⌥-drag)

    func columnSelect(from a: NSPoint, to b: NSPoint) {
        guard let f = font else { return }
        let charWidth = ("M" as NSString).size(withAttributes: [.font: f]).width
        let padding = textContainer?.lineFragmentPadding ?? 0
        func col(_ x: CGFloat) -> Int { max(0, Int(((x - textContainerOrigin.x - padding) / charWidth).rounded())) }
        let lineA = lineIndex.line(at: characterIndexForInsertion(at: a))
        let lineB = lineIndex.line(at: characterIndexForInsertion(at: b))
        let (c1, c2) = (min(col(a.x), col(b.x)), max(col(a.x), col(b.x)))
        var ranges: [NSRange] = []
        for line in min(lineA, lineB)...max(lineA, lineB) {
            let content = lineIndex.contentRange(ofLine: line, in: nsText)
            let start = min(c1, content.length)
            let end = min(c2, content.length)
            ranges.append(NSRange(location: content.location + start, length: max(0, end - start)))
        }
        setCursors(ranges)
    }

    // MARK: Drawing

    func drawExtraCursors(in dirtyRect: NSRect) {
        guard let lm = layoutManager, let tc = textContainer else { return }
        let origin = textContainerOrigin
        if isEditingAllInScope {
            // Outline each occurrence being edited together.
            NSColor.controlAccentColor.withAlphaComponent(0.6).setStroke()
            for r in allSelections {
                guard let word = identifierRange(at: r.location) else { continue }
                let g = lm.glyphRange(forCharacterRange: word, actualCharacterRange: nil)
                var rect = lm.boundingRect(forGlyphRange: g, in: tc).offsetBy(dx: origin.x, dy: origin.y)
                rect = rect.insetBy(dx: -1.5, dy: 0.5)
                guard rect.intersects(dirtyRect) else { continue }
                let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
                path.lineWidth = 1
                path.stroke()
            }
        }
        for r in extraSelections {
            if r.length > 0 {
                let g = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
                EditorTheme.selection.setFill()
                lm.enumerateEnclosingRects(forGlyphRange: g, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { rect, _ in
                    rect.offsetBy(dx: origin.x, dy: origin.y).fill(using: .plusDarker)
                }
            }
            if let caret = caretRect(at: r.length > 0 ? NSMaxRange(r) : r.location), caret.intersects(dirtyRect) {
                insertionPointColor.setFill()
                caret.fill()
            }
        }
    }

    private func caretRect(at index: Int) -> NSRect? {
        guard let lm = layoutManager else { return nil }
        let length = nsText.length
        let origin = textContainerOrigin
        if index >= length {
            if length == 0 || nsText.character(at: length - 1) == 10 {
                let extra = lm.extraLineFragmentRect
                guard !extra.isEmpty else { return nil }
                return NSRect(x: extra.minX + origin.x + (textContainer?.lineFragmentPadding ?? 0), y: extra.minY + origin.y, width: 1.5, height: extra.height)
            }
            let g = lm.glyphIndexForCharacter(at: length - 1)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let box = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: textContainer!)
            return NSRect(x: box.maxX + origin.x, y: frag.minY + origin.y, width: 1.5, height: frag.height)
        }
        let g = lm.glyphIndexForCharacter(at: index)
        let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let x = frag.minX + lm.location(forGlyphAt: g).x
        return NSRect(x: x + origin.x, y: frag.minY + origin.y, width: 1.5, height: frag.height)
    }
}

extension CodeTextView {
    /// Insert a snippet at the cursor, indented to the current line, and select its first placeholder.
    func insertSnippet(_ code: String) {
        clearExtraCursors()
        let sel = selectedRange()
        let lineStart = nsText.lineRange(for: NSRange(location: sel.location, length: 0)).location
        let indent = nsText.substring(with: NSRange(location: lineStart, length: sel.location - lineStart)).leadingWhitespace()
        replace(sel, with: code.replacingOccurrences(of: "\n", with: "\n" + indent), selecting: NSRange(location: sel.location, length: 0))
        selectNextPlaceholder()
    }
}

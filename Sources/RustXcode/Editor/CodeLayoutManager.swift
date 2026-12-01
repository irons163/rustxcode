import AppKit

/// TextKit 1 layout manager for the code editor. It renders:
/// - Xcode-style `<#placeholder#>` tokens: delimiters become thin spacing glyphs and the token gets a rounded background.
/// - Code folds: folded text is hidden (null glyphs, newlines with zero advancement) and the first folded
///   character is drawn as an Xcode-style "⋯" capsule. Folds are per layout manager, i.e. per editor view.
final class CodeLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    override init() {
        super.init()
        delegate = self
        allowsNonContiguousLayout = true
        usesFontLeading = true
    }

    required init?(coder: NSCoder) { fatalError() }

    weak var codeView: NSTextView?

    static let capsuleWidth: CGFloat = 28

    // MARK: Folding model

    /// Sorted, non-overlapping hidden ranges.
    private(set) var folds: [NSRange] = []
    var onFoldsChanged: (() -> Void)?

    /// Fold whose hidden range contains `index` (inclusive start).
    func fold(containing index: Int) -> NSRange? {
        var lo = 0, hi = folds.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let f = folds[mid]
            if index < f.location { hi = mid - 1 }
            else if index >= NSMaxRange(f) { lo = mid + 1 }
            else { return f }
        }
        return nil
    }

    /// Fold whose interior strictly contains `index` (a caret there would be invisible).
    func fold(strictlyContaining index: Int) -> NSRange? {
        guard let f = fold(containing: index), index > f.location else { return nil }
        return f
    }

    /// True if a line starting at `lineStart` is hidden inside a fold.
    func isLineHidden(startingAt lineStart: Int) -> Bool {
        if let f = fold(containing: lineStart - 1), lineStart > f.location, lineStart <= NSMaxRange(f) { return true }
        if let f = fold(containing: lineStart), lineStart > f.location { return true }
        return false
    }

    func fold(_ range: NSRange) {
        guard range.length > 0, let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        // Absorb folds nested inside the new one; ignore if it overlaps another fold partially.
        var updated = folds.filter { !(range.location <= $0.location && NSMaxRange($0) <= NSMaxRange(range)) }
        if updated.contains(where: { NSIntersectionRange($0, range).length > 0 }) { return }
        updated.append(range)
        updated.sort { $0.location < $1.location }
        folds = updated
        invalidate(range)
    }

    func unfold(_ range: NSRange) {
        let before = folds.count
        folds.removeAll { $0 == range }
        if folds.count != before { invalidate(range) }
    }

    /// Unfold every fold intersecting `range` (used when navigating into folded code).
    @discardableResult
    func unfold(intersecting range: NSRange) -> Bool {
        let hit = folds.filter { f in
            NSIntersectionRange(f, range).length > 0 || (range.length == 0 && range.location > f.location && range.location < NSMaxRange(f))
        }
        guard !hit.isEmpty else { return false }
        folds.removeAll { hit.contains($0) }
        hit.forEach(invalidate)
        return true
    }

    func unfoldAll() {
        let old = folds
        folds = []
        old.forEach(invalidate)
    }

    /// Keep folds aligned with edits. `oldRange` is in pre-edit coordinates.
    func adjustFolds(forEdit oldRange: NSRange, newLength: Int) {
        guard !folds.isEmpty else { return }
        let delta = newLength - oldRange.length
        let oldEnd = NSMaxRange(oldRange)
        var result: [NSRange] = []
        var removed = false
        for f in folds {
            let fEnd = NSMaxRange(f)
            let touches: Bool
            if oldRange.length == 0 {
                touches = oldRange.location > f.location && oldRange.location < fEnd
            } else {
                touches = oldRange.location < fEnd && oldEnd > f.location
            }
            if touches { removed = true; pendingInvalidations.append(f); continue }
            if f.location >= oldEnd {
                result.append(NSRange(location: f.location + delta, length: f.length))
            } else {
                result.append(f)
            }
        }
        folds = result
        if removed { onFoldsChanged?() }
    }

    private var pendingInvalidations: [NSRange] = []

    /// Re-layout text revealed by folds that an edit removed (called after the edit is processed).
    func flushFoldInvalidations() {
        guard !pendingInvalidations.isEmpty, let length = textStorage?.length else { return }
        let ranges = pendingInvalidations
        pendingInvalidations = []
        for r in ranges { invalidate(NSIntersectionRange(r, NSRange(location: 0, length: length))) }
    }

    private func invalidate(_ range: NSRange) {
        guard let storage = textStorage else { return }
        let ns = storage.string as NSString
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: ns.length))
        let start = max(0, clamped.location - 1)
        let end = min(ns.length, NSMaxRange(clamped) + 1)
        let lines = ns.lineRange(for: NSRange(location: start, length: end - start))
        invalidateGlyphs(forCharacterRange: lines, changeInLength: 0, actualCharacterRange: nil)
        invalidateLayout(forCharacterRange: lines, actualCharacterRange: nil)
        if let tv = codeView {
            ensureLayout(forCharacterRange: lines)
            tv.sizeToFit()
            tv.needsDisplay = true
            tv.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
        onFoldsChanged?()
    }

    /// Rect of the "⋯" capsule for a fold, in text view coordinates.
    func capsuleRect(for fold: NSRange) -> NSRect? {
        guard let tv = codeView, let container = tv.textContainer, fold.location < (textStorage?.length ?? 0) else { return nil }
        let g = glyphIndexForCharacter(at: fold.location)
        var r = boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: container)
        r.origin.x += tv.textContainerOrigin.x
        r.origin.y += tv.textContainerOrigin.y
        let fontHeight = (tv.font?.pointSize ?? 13) * 1.3
        let inset = max(0, (r.height - fontHeight) / 2)
        return r.insetBy(dx: 2, dy: inset)
    }

    // MARK: Drawing

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage else { return }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        drawFoldCapsules(in: charRange)
        let ns = storage.string as NSString
        guard ns.range(of: "<#", options: [], range: charRange).location != NSNotFound
                || ns.range(of: "#>", options: [], range: charRange).location != NSNotFound else { return }
        let selected = codeView?.selectedRange() ?? NSRange(location: NSNotFound, length: 0)
        storage.enumerateAttribute(.rxPlaceholder, in: charRange, options: []) { value, range, _ in
            guard value != nil else { return }
            let glyphs = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard let container = self.textContainer(forGlyphAt: glyphs.location, effectiveRange: nil) else { return }
            let isSelected = NSIntersectionRange(selected, range).length == range.length && selected.length > 0
            (isSelected ? EditorTheme.placeholderSelectedFill : EditorTheme.placeholderFill).setFill()
            self.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                var r = rect.offsetBy(dx: origin.x, dy: origin.y)
                let inset = max(0, (r.height - (self.codeView?.font?.pointSize ?? 13) * 1.35) / 2)
                r = r.insetBy(dx: 0.5, dy: inset)
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            }
        }
    }

    private func drawFoldCapsules(in charRange: NSRange) {
        guard !folds.isEmpty, let tv = codeView else { return }
        for f in folds where NSLocationInRange(f.location, NSRange(location: charRange.location, length: charRange.length + 1)) {
            guard let rect = capsuleRect(for: f) else { continue }
            EditorTheme.foldCapsule.setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: (tv.font?.pointSize ?? 13) * 0.9, weight: .heavy),
                .foregroundColor: EditorTheme.foldCapsuleText,
            ]
            let dots = "⋯" as NSString
            let size = dots.size(withAttributes: attrs)
            dots.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
        }
    }

    // MARK: NSLayoutManagerDelegate

    func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes charIndexes: UnsafePointer<Int>,
                       font aFont: NSFont,
                       forGlyphRange glyphRange: NSRange) -> Int {
        guard let storage = layoutManager.textStorage, glyphRange.length > 0 else { return 0 }
        let first = charIndexes[0], last = charIndexes[glyphRange.length - 1]
        let ns = storage.string as NSString
        let span = NSRange(location: first, length: min(ns.length, last + 1) - first)
        guard span.length > 0 else { return 0 }
        let hasPlaceholders = ns.range(of: "<#", options: [], range: span).location != NSNotFound
            || ns.range(of: "#>", options: [], range: span).location != NSNotFound
        let hasFolds = folds.contains { NSIntersectionRange($0, span).length > 0 }
        guard hasPlaceholders || hasFolds else { return 0 }

        var modified: [NSLayoutManager.GlyphProperty]? = nil
        func set(_ k: Int, _ p: NSLayoutManager.GlyphProperty) {
            if modified == nil { modified = Array(UnsafeBufferPointer(start: props, count: glyphRange.length)) }
            modified![k] = p
        }
        for k in 0..<glyphRange.length {
            let ci = charIndexes[k]
            guard ci < storage.length else { continue }
            if hasFolds, let f = fold(containing: ci) {
                if ci == f.location { set(k, .controlCharacter); continue }
                let ch = ns.character(at: ci)
                set(k, (ch == 10 || ch == 13) ? .controlCharacter : .null)
                continue
            }
            if hasPlaceholders, storage.attribute(.rxPlaceholderDelimiter, at: ci, effectiveRange: nil) != nil {
                set(k, .controlCharacter)
            }
        }
        guard let m = modified else { return 0 }
        m.withUnsafeBufferPointer { buf in
            layoutManager.setGlyphs(glyphs, properties: buf.baseAddress!, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        }
        return glyphRange.length
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        if let f = fold(containing: charIndex) {
            // The first folded character is the capsule; folded newlines must not break lines.
            return charIndex == f.location ? .whitespace : .zeroAdvancement
        }
        if let storage = layoutManager.textStorage, charIndex < storage.length,
           storage.attribute(.rxPlaceholderDelimiter, at: charIndex, effectiveRange: nil) != nil {
            return .whitespace
        }
        return action
    }

    func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int,
                       for textContainer: NSTextContainer, proposedLineFragment proposedRect: NSRect,
                       glyphPosition: NSPoint, characterIndex charIndex: Int) -> NSRect {
        if let f = fold(containing: charIndex), charIndex == f.location {
            return NSRect(x: glyphPosition.x, y: 0, width: Self.capsuleWidth, height: proposedRect.height)
        }
        return NSRect(x: glyphPosition.x, y: 0, width: 2.5, height: proposedRect.height)
    }
}

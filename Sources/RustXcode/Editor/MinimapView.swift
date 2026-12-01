import AppKit

/// Xcode-style minimap: a zoomed-out rendering of the file using token colors,
/// with the visible region highlighted. Click or drag to scroll.
final class MinimapView: NSView {
    weak var textView: CodeTextView?
    var tokensProvider: (() -> [Token])?

    private let lineHeight: CGFloat = 2.8
    private let charWidth: CGFloat = 1.15
    private let topInset: CGFloat = 4

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Minimap" }

    private var lineCount: Int { textView?.lineIndex.lineCount ?? 0 }

    /// Vertical scroll offset of the minimap content so the visible region is always shown.
    private func contentOffset() -> CGFloat {
        guard let tv = textView, let scroll = tv.enclosingScrollView else { return 0 }
        let total = CGFloat(lineCount) * lineHeight + topInset * 2
        guard total > bounds.height else { return 0 }
        let docHeight = max(1, tv.bounds.height - scroll.contentView.bounds.height)
        let fraction = min(1, max(0, scroll.contentView.bounds.minY / docHeight))
        return fraction * (total - bounds.height)
    }

    private func visibleLines() -> ClosedRange<Int>? {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
        let glyphs = lm.glyphRange(forBoundingRect: tv.visibleRect, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let a = tv.lineIndex.line(at: chars.location)
        let b = tv.lineIndex.line(at: NSMaxRange(chars))
        return a...max(a, b)
    }

    override func draw(_ dirtyRect: NSRect) {
        EditorTheme.background.setFill()
        bounds.fill()
        NSColor.separatorColor.withAlphaComponent(0.25).setFill()
        NSRect(x: 0, y: 0, width: 0.5, height: bounds.height).fill()
        guard let tv = textView else { return }
        let text = tv.nsText
        let index = tv.lineIndex
        let offset = contentOffset()
        let firstLine = max(0, Int((offset - topInset) / lineHeight))
        let lastLine = min(index.lineCount - 1, firstLine + Int(bounds.height / lineHeight) + 1)
        guard firstLine <= lastLine else { return }

        // Visible region
        if let vis = visibleLines() {
            let y = topInset + CGFloat(vis.lowerBound) * lineHeight - offset
            let h = CGFloat(vis.count) * lineHeight
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSRect(x: 0.5, y: y, width: bounds.width - 0.5, height: max(h, 6)).fill()
        }

        let tokens = tokensProvider?() ?? []
        let startOffset = index.lineStart(firstLine)
        var lo = 0, hi = tokens.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tokens[mid].end <= startOffset { lo = mid + 1 } else { hi = mid }
        }
        var k = lo
        let barHeight = lineHeight * 0.72
        for line in firstLine...lastLine {
            let y = topInset + CGFloat(line) * lineHeight - offset
            let content = index.contentRange(ofLine: line, in: text)
            let lineEnd = NSMaxRange(content)
            if tokens.isEmpty {
                // No tokens (plain text): draw the line's extent.
                let lead = leadingSpaces(text, content)
                if content.length > lead {
                    EditorTheme.text.withAlphaComponent(0.35).setFill()
                    NSRect(x: 6 + CGFloat(lead) * charWidth, y: y, width: CGFloat(content.length - lead) * charWidth, height: barHeight).fill()
                }
                continue
            }
            while k < tokens.count, tokens[k].location < lineEnd {
                let t = tokens[k]
                let start = max(t.location, content.location)
                let end = min(t.end, lineEnd)
                if end > start {
                    let col = start - content.location
                    let alpha: CGFloat = (t.kind == .identifier || t.kind == .punctuation || t.kind == .plain) ? 0.45 : 0.85
                    EditorTheme.color(for: t.kind).withAlphaComponent(alpha).setFill()
                    let x = 6 + CGFloat(col) * charWidth
                    if x < bounds.width {
                        NSRect(x: x, y: y, width: min(CGFloat(end - start) * charWidth, bounds.width - x), height: barHeight).fill()
                    }
                }
                if t.end > lineEnd { break }
                k += 1
            }
        }
    }

    private func leadingSpaces(_ text: NSString, _ range: NSRange) -> Int {
        var n = 0
        while n < range.length {
            let c = text.character(at: range.location + n)
            if c != 32 && c != 9 { break }
            n += 1
        }
        return n
    }

    override func mouseDown(with event: NSEvent) { scrollTo(event) }
    override func mouseDragged(with event: NSEvent) { scrollTo(event) }

    private func scrollTo(_ event: NSEvent) {
        guard let tv = textView, let scroll = tv.enclosingScrollView else { return }
        let p = convert(event.locationInWindow, from: nil)
        let line = max(0, min(lineCount - 1, Int((p.y + contentOffset() - topInset) / lineHeight)))
        guard let rect = tv.lineRect(line) else { return }
        let visibleHeight = scroll.contentView.bounds.height
        let maxY = max(0, tv.bounds.height - visibleHeight)
        let y = min(maxY, max(0, rect.midY - visibleHeight / 2))
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        needsDisplay = true
    }
}

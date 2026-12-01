import AppKit

/// Xcode's Authors view: who last changed each block of lines, beside the editor.
final class BlameView: NSView {
    weak var textView: CodeTextView?
    var linesProvider: (() -> [BlameLine])?
    var onClick: ((BlameLine, NSRect) -> Void)?

    override var isFlipped: Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Authors" }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    /// Recent changes get a stronger accent, older ones fade (like Xcode's author coloring).
    private func ageColor(_ date: Date?) -> NSColor {
        guard let date else { return NSColor.controlAccentColor }
        let days = max(0, -date.timeIntervalSinceNow / 86400)
        let alpha = max(0.15, 1 - min(1, days / 365))
        return NSColor(hex: 0xE8892E).withAlphaComponent(alpha)
    }

    private struct Row { var line: Int; var rect: NSRect }

    private func visibleRows() -> [Row] {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return [] }
        let glyphs = lm.glyphRange(forBoundingRect: tv.visibleRect, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var line = tv.lineIndex.line(at: chars.location)
        let last = tv.lineIndex.line(at: NSMaxRange(chars))
        var rows: [Row] = []
        while line <= last, line < tv.lineIndex.lineCount {
            if let r = tv.lineRect(line) {
                let top = convert(NSPoint(x: 0, y: r.minY), from: tv).y
                rows.append(Row(line: line, rect: NSRect(x: 0, y: top, width: bounds.width, height: r.height)))
            }
            line += 1
        }
        return rows
    }

    override func draw(_ dirtyRect: NSRect) {
        EditorTheme.background.setFill()
        bounds.fill()
        NSColor.labelColor.withAlphaComponent(0.03).setFill()
        bounds.fill()
        NSColor.separatorColor.withAlphaComponent(0.4).setFill()
        NSRect(x: 0, y: 0, width: 0.5, height: bounds.height).fill()
        guard let blame = linesProvider?(), !blame.isEmpty else {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.tertiaryLabelColor]
            ("No authors (not committed)" as NSString).draw(at: NSPoint(x: 8, y: 6), withAttributes: attrs)
            return
        }
        let rows = visibleRows()
        let nameAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor.labelColor]
        let dateAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor]
        for (i, row) in rows.enumerated() where row.rect.intersects(dirtyRect) || i == 0 {
            guard row.line < blame.count else { continue }
            let entry = blame[row.line]
            ageColor(entry.date).setFill()
            NSRect(x: 2, y: row.rect.minY, width: 3, height: row.rect.height).fill()
            let startsBlock = row.line == 0 || i == 0 || blame[row.line - 1].sha != entry.sha
            guard startsBlock else { continue }
            if row.line > 0 {
                NSColor.separatorColor.withAlphaComponent(0.35).setFill()
                NSRect(x: 8, y: row.rect.minY, width: bounds.width - 12, height: 0.5).fill()
            }
            let date = entry.date.map { Self.relative.localizedString(for: $0, relativeTo: Date()) } ?? ""
            let dateSize = (date as NSString).size(withAttributes: dateAttrs)
            let y = row.rect.minY + (row.rect.height - dateSize.height) / 2
            (date as NSString).draw(at: NSPoint(x: bounds.width - dateSize.width - 6, y: y), withAttributes: dateAttrs)
            let nameRect = NSRect(x: 10, y: y, width: bounds.width - dateSize.width - 22, height: dateSize.height + 2)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            var attrs = nameAttrs
            attrs[.paragraphStyle] = style
            (entry.author as NSString).draw(with: nameRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let blame = linesProvider?(), let row = visibleRows().first(where: { $0.rect.minY <= p.y && p.y < $0.rect.maxY }),
              row.line < blame.count else { return }
        onClick?(blame[row.line], row.rect)
    }
}

import AppKit

enum TestStatus: Equatable {
    case unknown, running, passed, failed, skipped
}

enum LineChange: Equatable { case added, modified, deleted }

@MainActor
protocol GutterDelegate: AnyObject {
    func gutterToggleBreakpoint(line: Int)
    func gutterSetBreakpointEnabled(line: Int, enabled: Bool)
    func gutterRemoveBreakpoint(line: Int)
    func gutterRunTest(line: Int)
    func gutterEditBreakpoint(line: Int, rect: NSRect, in view: NSView)
}

/// Xcode-style gutter: line numbers, blue breakpoint tags, test diamonds, PC arrow.
final class GutterView: NSRulerView {
    weak var codeView: CodeTextView?
    weak var gutterDelegate: GutterDelegate?
    var breakpoints: [Int: Bool] = [:] { didSet { if breakpoints != oldValue { needsDisplay = true } } }
    var tests: [Int: TestStatus] = [:] { didSet { if tests != oldValue { needsDisplay = true } } }
    var changes: [Int: LineChange] = [:] { didSet { if changes != oldValue { needsDisplay = true } } }
    var debugLine: Int? { didSet { if debugLine != oldValue { needsDisplay = true } } }
    var breakpointsActive = true { didSet { if breakpointsActive != oldValue { needsDisplay = true } } }
    private var hoverLine: Int?
    private var hoverFoldBlock: FoldBlock? {
        didSet {
            guard hoverFoldBlock != oldValue else { return }
            codeView?.foldHighlight = hoverFoldBlock
            needsDisplay = true
        }
    }

    /// Line execution counts from code coverage (0-based line → count).
    var coverage: [Int: Int] = [:] { didSet { if coverage != oldValue { updateThickness(); needsDisplay = true } } }

    /// Width of the ribbon at the gutter's right edge (folding; wider when showing coverage counts).
    var ribbonWidth: CGFloat { coverage.isEmpty ? 12 : 30 }
    private var contentWidth: CGFloat { ruleThickness - ribbonWidth }

    init(textView: CodeTextView) {
        super.init(scrollView: textView.enclosingScrollView!, orientation: .verticalRuler)
        codeView = textView
        clientView = textView
        clipsToBounds = true
        updateThickness()
    }

    required init(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // NSRulerView's default accessibility press opens a "ruler marker" dialog; expose the
    // gutter as a group whose press toggles a breakpoint on the caret line instead.
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Gutter" }
    override func accessibilityHelp() -> String? { "Press to toggle a breakpoint on the current line" }
    override func accessibilityPerformPress() -> Bool {
        guard let tv = codeView else { return false }
        gutterDelegate?.gutterToggleBreakpoint(line: tv.lineIndex.line(at: tv.selectedRange().location))
        return true
    }

    // Each visible line number is its own accessibility button, so VoiceOver and other
    // assistive apps can set breakpoints on a specific line, like clicking it.
    private var lineElements: [Int: GutterLineElement] = [:]

    private func lineElement(_ line: Int) -> GutterLineElement {
        if let element = lineElements[line] { return element }
        let element = GutterLineElement(gutter: self, line: line)
        lineElements[line] = element
        return element
    }

    override func accessibilityChildren() -> [Any]? {
        let lines = visibleLines().map(\.line)
        lineElements = lineElements.filter { lines.contains($0.key) }
        return lines.map(lineElement)
    }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard let window else { return self }
        let p = convert(window.convertPoint(fromScreen: point), from: nil)
        guard p.x < contentWidth, let line = line(at: p) else { return self }
        return lineElement(line)
    }

    func accessibilityFrame(ofLine line: Int) -> NSRect {
        guard let geo = visibleLines().first(where: { $0.line == line }) else { return .zero }
        return NSAccessibility.screenRect(fromView: self, rect: NSRect(x: 0, y: geo.rect.minY, width: contentWidth, height: geo.rect.height))
    }

    func accessibilityDescription(ofLine line: Int) -> String {
        if tests[line] != nil { return "Test" }
        guard let enabled = breakpoints[line] else { return "No breakpoint" }
        return enabled ? "Breakpoint" : "Disabled breakpoint"
    }

    /// Same as clicking the line number: run the test, add a breakpoint, or toggle an existing one.
    func pressLine(_ line: Int) {
        if tests[line] != nil {
            gutterDelegate?.gutterRunTest(line: line)
        } else if let enabled = breakpoints[line] {
            gutterDelegate?.gutterSetBreakpointEnabled(line: line, enabled: !enabled)
        } else {
            gutterDelegate?.gutterToggleBreakpoint(line: line)
        }
    }

    func removeBreakpoint(line: Int) { gutterDelegate?.gutterRemoveBreakpoint(line: line) }

    private var numberFont: NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: max(9, (codeView?.font?.pointSize ?? 13) - 1.5), weight: .regular)
    }

    func updateThickness() {
        let lines = codeView?.lineIndex.lineCount ?? 1
        let digits = max(3, String(lines).count)
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: numberFont]).width
        let showNumbers = AppSettings.shared.showLineNumbers
        let thickness = ceil((showNumbers ? CGFloat(digits) * digitWidth : 6) + 24 + ribbonWidth)
        if abs(ruleThickness - thickness) > 0.5 { ruleThickness = thickness }
    }

    override var requiredThickness: CGFloat { ruleThickness }

    override func draw(_ dirtyRect: NSRect) {
        EditorTheme.background.setFill()
        dirtyRect.fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    private struct LineGeometry { var line: Int; var rect: NSRect; var baseline: CGFloat }

    private func visibleLines() -> [LineGeometry] {
        guard let tv = codeView, let lm = tv.layoutManager, let tc = tv.textContainer else { return [] }
        let text = tv.nsText
        let index = tv.lineIndex
        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var line = index.line(at: chars.location)
        var result: [LineGeometry] = []
        let origin = tv.textContainerOrigin
        // Newline glyphs report no usable baseline; borrow one from a visible line with text.
        var standardBaseline: CGFloat?
        var probe = line
        while standardBaseline == nil, probe < min(index.lineCount, line + 200) {
            let content = index.contentRange(ofLine: probe, in: text)
            if content.length > 0, !tv.isLineHidden(probe) {
                standardBaseline = lm.location(forGlyphAt: lm.glyphIndexForCharacter(at: content.location)).y
            }
            probe += 1
        }
        while line < index.lineCount {
            let start = index.lineStart(line)
            if start > NSMaxRange(chars) && !result.isEmpty { break }
            if tv.isLineHidden(line) { line += 1; continue }
            var frag: NSRect
            var baselineOffset: CGFloat
            if start >= text.length {
                frag = lm.extraLineFragmentRect
                guard !frag.isEmpty || text.length == 0 else { break }
                if frag.isEmpty { frag = NSRect(x: 0, y: 0, width: 10, height: (tv.font?.pointSize ?? 13) * 1.3) }
                baselineOffset = standardBaseline ?? (tv.font?.ascender ?? 10) * CGFloat(AppSettings.shared.lineHeight)
            } else {
                let g = lm.glyphIndexForCharacter(at: start)
                frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                let ch = text.character(at: start)
                baselineOffset = (ch == 10 || ch == 13) ? (standardBaseline ?? lm.location(forGlyphAt: g).y) : lm.location(forGlyphAt: g).y
            }
            let y = convert(NSPoint(x: 0, y: frag.minY + origin.y), from: tv).y
            result.append(LineGeometry(line: line, rect: NSRect(x: 0, y: y, width: ruleThickness, height: frag.height), baseline: y + baselineOffset))
            if y > bounds.maxY { break }
            line += 1
        }
        return result
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = codeView else { return }
        let currentLine = tv.lineIndex.line(at: tv.selectedRange().location)
        let font = numberFont
        let showNumbers = AppSettings.shared.showLineNumbers
        for geo in visibleLines() where geo.rect.intersects(rect) {
            let line = geo.line
            let rowRect = NSRect(x: 0, y: geo.rect.minY, width: contentWidth, height: min(geo.rect.height, (tv.font?.pointSize ?? 13) * CGFloat(AppSettings.shared.lineHeight) * 1.25))
            var numberColor = line == currentLine ? EditorTheme.lineNumberCurrent : EditorTheme.lineNumber

            if let enabled = breakpoints[line] {
                drawBreakpoint(in: rowRect, enabled: enabled && breakpointsActive)
                numberColor = .white
            }
            if let change = changes[line] {
                EditorTheme.changeBar.setFill()
                let bar = NSRect(x: contentWidth - 2, y: geo.rect.minY, width: 2, height: change == .deleted ? 2 : geo.rect.height)
                bar.fill()
            }

            if let status = tests[line] {
                drawTestDiamond(in: rowRect, status: status, hovered: hoverLine == line)
                continue
            }
            if let d = debugLine, d == line {
                drawPCArrow(in: rowRect)
                numberColor = .white
            }
            guard showNumbers else { continue }
            let label = "\(line + 1)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: numberColor]
            let size = label.size(withAttributes: attrs)
            let x = contentWidth - size.width - 7
            label.draw(at: NSPoint(x: x, y: geo.baseline - font.ascender), withAttributes: attrs)
        }
        drawRibbon(in: rect)
    }

    /// Xcode's code folding ribbon: a band for the hovered block, and markers on folded lines.
    private func drawRibbon(in rect: NSRect) {
        guard let tv = codeView else { return }
        let geos = visibleLines()
        let ribbonX = contentWidth + 2
        let ribbonW = ribbonWidth - 4
        if !coverage.isEmpty {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .medium)
            for g in geos where g.rect.intersects(rect) {
                guard let count = coverage[g.line] else { continue }
                let band = NSRect(x: ribbonX, y: g.rect.minY, width: ribbonW, height: g.rect.height)
                (count == 0 ? NSColor(hex: 0xE5483E, alpha: 0.55) : NSColor(hex: 0x34B35A, alpha: 0.22)).setFill()
                band.fill()
                guard count > 0 else { continue }
                let label = (count >= 10_000 ? "\(count / 1000)k" : "\(count)") as NSString
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: EditorTheme.lineNumber]
                let size = label.size(withAttributes: attrs)
                label.draw(at: NSPoint(x: band.maxX - size.width - 2, y: band.midY - size.height / 2), withAttributes: attrs)
            }
        }
        if let block = hoverFoldBlock {
            let top = geos.first { $0.line >= block.startLine }?.rect.minY ?? 0
            let bottom = geos.last { $0.line <= block.endLine }?.rect.maxY ?? bounds.maxY
            if bottom > top {
                EditorTheme.foldRibbon.setFill()
                NSBezierPath(roundedRect: NSRect(x: ribbonX, y: top + 1, width: ribbonW, height: bottom - top - 2), xRadius: 3, yRadius: 3).fill()
            }
            if let g = geos.first(where: { $0.line == block.startLine }) {
                drawChevron(in: NSRect(x: ribbonX, y: g.rect.minY, width: ribbonW, height: min(g.rect.height, 18)), folded: false)
            }
        }
        guard let lm = tv.codeLayout, !lm.folds.isEmpty else { return }
        for g in geos where g.rect.intersects(rect) {
            let lineRange = tv.lineIndex.fullRange(ofLine: g.line)
            if lm.folds.contains(where: { NSLocationInRange($0.location, lineRange) }) {
                drawChevron(in: NSRect(x: ribbonX, y: g.rect.minY, width: ribbonW, height: min(g.rect.height, 18)), folded: true)
            }
        }
    }

    private func drawChevron(in rect: NSRect, folded: Bool) {
        let c = NSPoint(x: rect.midX, y: rect.midY)
        let s: CGFloat = 3.5
        let path = NSBezierPath()
        if folded {
            path.move(to: NSPoint(x: c.x - s * 0.6, y: c.y - s))
            path.line(to: NSPoint(x: c.x + s * 0.8, y: c.y))
            path.line(to: NSPoint(x: c.x - s * 0.6, y: c.y + s))
        } else {
            path.move(to: NSPoint(x: c.x - s, y: c.y - s * 0.6))
            path.line(to: NSPoint(x: c.x + s, y: c.y - s * 0.6))
            path.line(to: NSPoint(x: c.x, y: c.y + s * 0.8))
        }
        path.close()
        EditorTheme.lineNumberCurrent.withAlphaComponent(0.75).setFill()
        path.fill()
    }

    private func drawBreakpoint(in rect: NSRect, enabled: Bool) {
        let h = rect.height - 2
        let r = NSRect(x: 2, y: rect.minY + 1, width: contentWidth - 3, height: h)
        let path = NSBezierPath()
        let tip: CGFloat = min(7, h / 2)
        path.move(to: NSPoint(x: r.minX + 3, y: r.minY))
        path.line(to: NSPoint(x: r.maxX - tip, y: r.minY))
        path.line(to: NSPoint(x: r.maxX, y: r.midY))
        path.line(to: NSPoint(x: r.maxX - tip, y: r.maxY))
        path.line(to: NSPoint(x: r.minX + 3, y: r.maxY))
        path.appendArc(withCenter: NSPoint(x: r.minX + 3, y: r.maxY - 3), radius: 3, startAngle: 90, endAngle: 180)
        path.line(to: NSPoint(x: r.minX, y: r.minY + 3))
        path.appendArc(withCenter: NSPoint(x: r.minX + 3, y: r.minY + 3), radius: 3, startAngle: 180, endAngle: 270)
        path.close()
        (enabled ? EditorTheme.breakpoint : EditorTheme.breakpointDisabled).setFill()
        path.fill()
    }

    private func drawPCArrow(in rect: NSRect) {
        let h = rect.height - 2
        let r = NSRect(x: 2, y: rect.minY + 1, width: contentWidth - 3, height: h)
        let path = NSBezierPath()
        let tip: CGFloat = min(7, h / 2)
        path.move(to: NSPoint(x: r.minX, y: r.minY))
        path.line(to: NSPoint(x: r.maxX - tip, y: r.minY))
        path.line(to: NSPoint(x: r.maxX, y: r.midY))
        path.line(to: NSPoint(x: r.maxX - tip, y: r.maxY))
        path.line(to: NSPoint(x: r.minX, y: r.maxY))
        path.close()
        NSColor(hex: 0x34B35A).withAlphaComponent(breakpoints.isEmpty ? 1 : 0.9).setFill()
        path.fill()
    }

    private func drawTestDiamond(in rect: NSRect, status: TestStatus, hovered: Bool) {
        let size = min(rect.height - 3, 15)
        let center = NSPoint(x: contentWidth - 7 - size / 2, y: rect.midY)
        let diamond = NSBezierPath()
        diamond.move(to: NSPoint(x: center.x, y: center.y - size / 2))
        diamond.line(to: NSPoint(x: center.x + size / 2, y: center.y))
        diamond.line(to: NSPoint(x: center.x, y: center.y + size / 2))
        diamond.line(to: NSPoint(x: center.x - size / 2, y: center.y))
        diamond.close()
        let color: NSColor
        let symbol: String?
        switch status {
        case .passed: color = NSColor(hex: 0x34B35A); symbol = hovered ? "play.fill" : "checkmark"
        case .failed: color = NSColor(hex: 0xE5483E); symbol = hovered ? "play.fill" : "xmark"
        case .running: color = NSColor(hex: 0x8E8E93); symbol = nil
        case .skipped: color = NSColor(hex: 0x8E8E93); symbol = hovered ? "play.fill" : "minus"
        case .unknown: color = hovered ? EditorTheme.breakpoint : EditorTheme.lineNumber; symbol = hovered ? "play.fill" : nil
        }
        if status == .unknown && !hovered {
            color.setStroke()
            diamond.lineWidth = 1.2
            diamond.stroke()
            return
        }
        color.setFill()
        diamond.fill()
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size * 0.42, weight: .black).applying(.init(paletteColors: [.white]))) {
            let r = NSRect(x: center.x - img.size.width / 2, y: center.y - img.size.height / 2, width: img.size.width, height: img.size.height)
            img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private func line(at point: NSPoint) -> Int? {
        for geo in visibleLines() where point.y >= geo.rect.minY && point.y < geo.rect.maxY { return geo.line }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let line = line(at: p) else { return }
        if p.x >= contentWidth {
            codeView?.toggleFold(atLine: line)
            hoverFoldBlock = nil
            return
        }
        if tests[line] != nil {
            gutterDelegate?.gutterRunTest(line: line)
            return
        }
        if event.modifierFlags.contains(.control) {
            showMenu(for: line, event: event)
            return
        }
        if breakpoints[line] != nil {
            // Xcode: click toggles enabled, double-click edits, drag out of the gutter deletes.
            pendingToggle?.cancel()
            if event.clickCount >= 2 {
                editBreakpoint(line: line)
                return
            }
            pressedBreakpointLine = line
            draggedOut = false
            return
        }
        gutterDelegate?.gutterToggleBreakpoint(line: line)
    }

    private var pressedBreakpointLine: Int?
    private var draggedOut = false
    private var pendingToggle: DispatchWorkItem?

    override func mouseDragged(with event: NSEvent) {
        guard pressedBreakpointLine != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        let outside = !bounds.insetBy(dx: -8, dy: -8).contains(p) || p.x > bounds.maxX + 4
        if outside != draggedOut {
            draggedOut = outside
            (outside ? NSCursor.disappearingItem : NSCursor.arrow).set()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let line = pressedBreakpointLine else { return }
        pressedBreakpointLine = nil
        if draggedOut {
            NSCursor.arrow.set()
            gutterDelegate?.gutterRemoveBreakpoint(line: line)
            return
        }
        guard let enabled = breakpoints[line] else { return }
        // Wait for a possible second click (double-click edits instead of toggling).
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.gutterDelegate?.gutterSetBreakpointEnabled(line: line, enabled: !enabled) }
        }
        pendingToggle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    func editBreakpoint(line: Int) {
        guard let geo = visibleLines().first(where: { $0.line == line }) else { return }
        gutterDelegate?.gutterEditBreakpoint(line: line, rect: NSRect(x: 0, y: geo.rect.minY, width: contentWidth, height: geo.rect.height), in: self)
    }

    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let line = line(at: p) else { return }
        showMenu(for: line, event: event)
    }

    private func showMenu(for line: Int, event: NSEvent) {
        let menu = NSMenu()
        if let enabled = breakpoints[line] {
            menu.addItem(ClosureMenuItem(title: "Edit Breakpoint…") { [weak self] in self?.editBreakpoint(line: line) })
            menu.addItem(ClosureMenuItem(title: enabled ? "Disable Breakpoint" : "Enable Breakpoint") { [weak self] in
                self?.gutterDelegate?.gutterSetBreakpointEnabled(line: line, enabled: !enabled)
            })
            menu.addItem(ClosureMenuItem(title: "Delete Breakpoint") { [weak self] in
                self?.gutterDelegate?.gutterRemoveBreakpoint(line: line)
            })
        } else {
            menu.addItem(ClosureMenuItem(title: "Add Breakpoint") { [weak self] in
                self?.gutterDelegate?.gutterToggleBreakpoint(line: line)
            })
        }
        if tests[line] != nil {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "Run Test") { [weak self] in self?.gutterDelegate?.gutterRunTest(line: line) })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Fold") { [weak self] in self?.codeView?.toggleFold(atLine: line) })
        menu.addItem(ClosureMenuItem(title: "Unfold All") { [weak self] in self?.codeView?.unfoldAllBlocks(nil) })
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let l = line(at: p)
        let newHover = (l != nil && tests[l!] != nil && p.x < contentWidth) ? l : nil
        if newHover != hoverLine { hoverLine = newHover; needsDisplay = true }
        if let l, p.x >= contentWidth, let blocks = codeView?.foldBlocksProvider?() {
            hoverFoldBlock = FoldingAnalyzer.block(atLine: l, in: blocks)
        } else {
            hoverFoldBlock = nil
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverLine != nil { hoverLine = nil; needsDisplay = true }
        hoverFoldBlock = nil
    }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, keyEquivalent: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

/// Accessibility element for one line number in the gutter.
final class GutterLineElement: NSAccessibilityElement {
    private weak var gutter: GutterView?
    let line: Int

    init(gutter: GutterView, line: Int) {
        self.gutter = gutter
        self.line = line
        super.init()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "Line \(line + 1)" }
    override func accessibilityParent() -> Any? { gutter }

    override func accessibilityValue() -> Any? {
        MainActor.assumeIsolated { gutter?.accessibilityDescription(ofLine: line) }
    }

    override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated { gutter?.accessibilityFrame(ofLine: line) ?? .zero }
    }

    override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated {
            guard let gutter else { return false }
            gutter.pressLine(line)
            return true
        }
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let line = self.line
        let hasBreakpoint = MainActor.assumeIsolated { gutter?.breakpoints[line] != nil }
        guard hasBreakpoint else { return nil }
        return [
            NSAccessibilityCustomAction(name: "Edit Breakpoint") { [weak gutter] in
                MainActor.assumeIsolated { gutter?.editBreakpoint(line: line) }
                return true
            },
            NSAccessibilityCustomAction(name: "Delete Breakpoint") { [weak gutter] in
                MainActor.assumeIsolated { gutter?.removeBreakpoint(line: line) }
                return true
            },
        ]
    }
}

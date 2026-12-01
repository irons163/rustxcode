import AppKit
import SwiftUI

/// Converts LSP snippet syntax to Xcode `<#placeholder#>` tokens.
enum Snippet {
    static func toPlaceholders(_ snippet: String) -> (text: String, cursor: Int?) {
        let chars = Array(snippet.utf16)
        var out: [UInt16] = []
        var cursor: Int?
        var i = 0

        func readNumber() -> Int? {
            var j = i
            var v = 0
            while j < chars.count, isDigit(chars[j]) { v = v * 10 + Int(chars[j] - 48); j += 1 }
            guard j > i else { return nil }
            i = j
            return v
        }

        /// Parses until the matching `}` and returns the plain text of the placeholder.
        func readPlaceholderText() -> String {
            var depth = 1
            var text: [UInt16] = []
            while i < chars.count {
                let c = chars[i]
                if c == 92, i + 1 < chars.count { text.append(chars[i + 1]); i += 2; continue }
                if c == 36, i + 1 < chars.count, chars[i + 1] == 123 { // ${ nested
                    i += 2
                    _ = readNumber()
                    if i < chars.count, chars[i] == 58 { i += 1 }
                    depth += 1
                    continue
                }
                if c == 125 {
                    depth -= 1
                    i += 1
                    if depth == 0 { break }
                    continue
                }
                if c == 36, i + 1 < chars.count, isDigit(chars[i + 1]) { i += 1; _ = readNumber(); continue }
                text.append(c)
                i += 1
            }
            return String(utf16CodeUnits: text, count: text.count)
        }

        while i < chars.count {
            let c = chars[i]
            if c == 92, i + 1 < chars.count { // backslash escape
                out.append(chars[i + 1]); i += 2; continue
            }
            if c == 36, i + 1 < chars.count {
                if isDigit(chars[i + 1]) {
                    i += 1
                    let n = readNumber() ?? 0
                    if cursor == nil || n == 0 && cursor == nil { cursor = out.count }
                    continue
                }
                if chars[i + 1] == 123 {
                    i += 2
                    let n = readNumber() ?? 0
                    if i < chars.count, chars[i] == 58 { // :
                        i += 1
                        let text = readPlaceholderText()
                        if text.isEmpty { if cursor == nil { cursor = out.count } }
                        else { out.append(contentsOf: Array("<#\(text)#>".utf16)) }
                        continue
                    }
                    if i < chars.count, chars[i] == 124 { // |choice|
                        i += 1
                        var choice: [UInt16] = []
                        while i < chars.count, chars[i] != 44, chars[i] != 124 { choice.append(chars[i]); i += 1 }
                        while i < chars.count, chars[i] != 125 { i += 1 }
                        i += 1
                        out.append(contentsOf: Array("<#".utf16) + choice + Array("#>".utf16))
                        continue
                    }
                    while i < chars.count, chars[i] != 125 { i += 1 }
                    i += 1
                    if cursor == nil || n == 0 { if cursor == nil { cursor = out.count } }
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return (String(utf16CodeUnits: out, count: out.count), cursor)
    }
}

/// Floating completion list anchored below the caret, styled after Xcode's.
@MainActor
final class CompletionController: NSObject, CompletionPresenting, NSTableViewDataSource, NSTableViewDelegate {
    unowned let document: EditorDocument
    private var panel: NSPanel?
    private var tableView: NSTableView!
    private var scrollView: NSScrollView!
    private var docField: NSTextField!
    private var docContainer: NSView!
    private(set) var allItems: [CompletionItem] = []
    private(set) var filtered: [(item: CompletionItem, match: Fuzzy.Match)] = []
    private var wordStart = 0
    private var requestTask: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    private var isIncomplete = false
    private var generation = 0

    static let rowHeight: CGFloat = 22
    static let typeColumnWidth: CGFloat = 120
    static let width: CGFloat = 560

    init(document: EditorDocument) {
        self.document = document
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    // MARK: Requesting

    func request(explicit: Bool) {
        guard let tv = document.textView, let ws = document.workspace else { return }
        let caret = tv.selectedRange().location
        let s = document.nsText
        var start = caret
        while start > 0, isIdentChar(s.character(at: start - 1)) { start -= 1 }
        var trigger: String? = nil
        if start == caret, caret > 0 {
            let prev = s.character(at: caret - 1)
            if prev == 46 { trigger = "." }
            else if prev == 58 { trigger = ":" }
            else if !explicit { return }
        }
        if !explicit && trigger == nil && caret - start < 1 { return }
        // Don't complete inside comments/strings.
        if !explicit, let tok = document.highlighter.tokens.last(where: { $0.location < caret }),
           caret <= tok.end, tok.kind.isComment || tok.kind == .string || tok.kind == .character { return }
        wordStart = start
        generation += 1
        let gen = generation
        requestTask?.cancel()
        requestTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: explicit ? 0 : 60_000_000)
            guard let self, !Task.isCancelled, gen == self.generation else { return }
            guard let result = await ws.lsp.completion(self.document, offset: caret, trigger: trigger) else { return }
            guard !Task.isCancelled, gen == self.generation else { return }
            self.allItems = result.items
            self.isIncomplete = result.isIncomplete
            self.refilter(show: true)
        }
    }

    private var currentPrefix: String {
        guard let tv = document.textView else { return "" }
        let caret = tv.selectedRange().location
        guard caret >= wordStart, caret <= document.nsText.length else { return "" }
        return document.nsText.substring(with: NSRange(location: wordStart, length: caret - wordStart))
    }

    /// Show a given list (used by tests and by `request`).
    func present(items: [CompletionItem], wordStart start: Int, isIncomplete incomplete: Bool = false) {
        wordStart = start
        allItems = items
        isIncomplete = incomplete
        refilter(show: true)
    }

    private func refilter(show: Bool) {
        let prefix = currentPrefix
        var result: [(CompletionItem, Fuzzy.Match)] = []
        result.reserveCapacity(allItems.count)
        for item in allItems {
            if prefix.isEmpty { result.append((item, Fuzzy.Match(score: 0, indices: []))); continue }
            if let m = Fuzzy.match(prefix, in: item.filterText) {
                var score = m.score
                if item.filterText.hasPrefix(prefix) { score += 40 }
                else if item.filterText.lowercased().hasPrefix(prefix.lowercased()) { score += 25 }
                result.append((item, Fuzzy.Match(score: score, indices: Fuzzy.match(prefix, in: item.label)?.indices ?? [])))
            }
        }
        if prefix.isEmpty {
            result.sort { $0.0.sortText < $1.0.sortText }
        } else {
            result.sort { a, b in
                let ba = a.1.score / 10, bb = b.1.score / 10
                if ba != bb { return ba > bb }
                return a.0.sortText < b.0.sortText
            }
        }
        filtered = result.prefix(300).map { (item: $0.0, match: $0.1) }
        if filtered.isEmpty { dismiss(); return }
        // Exact single match that's already fully typed: hide like Xcode does.
        if filtered.count == 1, filtered[0].item.filterText == prefix, !filtered[0].item.isSnippet { dismiss(); return }
        if show || isVisible { present() }
    }

    func textDidChange() {
        guard isVisible, let tv = document.textView else { return }
        let caret = tv.selectedRange().location
        let s = document.nsText
        if caret < wordStart || (caret > wordStart && !isIdentChar(s.character(at: caret - 1))) {
            dismiss()
            return
        }
        if isIncomplete {
            request(explicit: true)
        } else {
            refilter(show: false)
        }
    }

    func selectionDidChange() {
        guard isVisible, let tv = document.textView else { return }
        let sel = tv.selectedRange()
        if sel.length > 0 || sel.location < wordStart { dismiss() }
    }

    // MARK: Presentation

    private func buildPanel() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = true

        let effect = NSVisualEffectView()
        effect.material = .menu
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 8
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.5
        effect.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.contentView = effect

        let table = NSTableView()
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c")))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.refusesFirstResponder = true
        tableView = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        scrollView = scroll

        let doc = NSTextField(wrappingLabelWithString: "")
        doc.font = NSFont.systemFont(ofSize: 11)
        doc.textColor = .secondaryLabelColor
        doc.maximumNumberOfLines = 3
        doc.lineBreakMode = .byTruncatingTail
        docField = doc
        let docBox = NSView()
        docBox.addSubview(doc)
        docContainer = docBox
        let sep = NSBox()
        sep.boxType = .separator

        for v in [scroll, sep, docBox] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(v)
        }
        doc.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: effect.topAnchor, constant: 4),
            sep.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            sep.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 2),
            docBox.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            docBox.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            docBox.topAnchor.constraint(equalTo: sep.bottomAnchor),
            docBox.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            docBox.heightAnchor.constraint(equalToConstant: 50),
            doc.leadingAnchor.constraint(equalTo: docBox.leadingAnchor, constant: 10),
            doc.trailingAnchor.constraint(equalTo: docBox.trailingAnchor, constant: -10),
            doc.centerYAnchor.constraint(equalTo: docBox.centerYAnchor),
        ])
        self.panel = panel
    }

    private func present() {
        guard let tv = document.textView, let window = tv.window else { return }
        if panel == nil { buildPanel() }
        guard let panel else { return }
        panel.appearance = tv.effectiveAppearance
        tableView.reloadData()
        let visibleRows = min(9, filtered.count)
        let height = CGFloat(visibleRows) * Self.rowHeight + 8 + 52
        var anchor = tv.firstRect(forCharacterRange: NSRange(location: wordStart, length: 0), actualRange: nil)
        if anchor.isEmpty && anchor.origin == .zero { anchor = window.convertToScreen(tv.convert(tv.bounds, to: nil)) }
        let x = anchor.minX - 22 - Self.typeColumnWidth - 8
        var y = anchor.minY - height - 2
        if let screen = window.screen, y < screen.visibleFrame.minY { y = anchor.maxY + 2 }
        panel.setFrame(NSRect(x: x, y: y, width: Self.width, height: height), display: true)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
        if tableView.selectedRow < 0 || tableView.selectedRow >= filtered.count {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        tableView.scrollRowToVisible(tableView.selectedRow)
        updateDocumentation()
    }

    func dismiss() {
        requestTask?.cancel()
        resolveTask?.cancel()
        generation += 1
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        filtered = []
    }

    func moveSelection(by delta: Int) {
        guard !filtered.isEmpty else { return }
        var row = tableView.selectedRow + delta
        row = max(0, min(filtered.count - 1, row))
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    @objc private func doubleClicked() { accept() }

    func accept() {
        let row = tableView?.selectedRow ?? -1
        guard row >= 0, row < filtered.count else { dismiss(); return }
        let item = filtered[row].item
        dismiss()
        insert(item)
    }

    private func insert(_ item: CompletionItem) {
        guard let tv = document.textView else { return }
        let caret = tv.selectedRange().location
        var range: NSRange
        if let r = item.editRange {
            let end = max(caret, NSMaxRange(r) + (caret - NSMaxRange(r) > 0 ? 0 : 0))
            range = NSRange(location: r.location, length: max(0, end - r.location))
        } else {
            range = NSRange(location: wordStart, length: max(0, caret - wordStart))
        }
        var text = item.insertText
        var cursor: Int? = nil
        if item.isSnippet {
            (text, cursor) = Snippet.toPlaceholders(item.insertText)
        }
        // Avoid doubling parentheses when completing a call before an existing "(".
        let ns = document.nsText
        if NSMaxRange(range) < ns.length, ns.character(at: NSMaxRange(range)) == 40, let paren = text.firstIndex(of: "(") {
            text = String(text[..<paren])
            cursor = nil
        }
        tv.replace(range, with: text, selecting: nil)
        let inserted = NSRange(location: range.location, length: (text as NSString).length)
        var delta = 0
        let extra = item.additionalEdits.filter { e in
            document.offset(line: e.startLine, column: e.startColumn) <= range.location
        }
        if !extra.isEmpty {
            let before = document.storage.length
            document.apply(extra)
            delta = document.storage.length - before
        }
        let shifted = NSRange(location: inserted.location + delta, length: inserted.length)
        if text.contains("<#") {
            tv.setSelectedRange(NSRange(location: shifted.location, length: 0))
            tv.selectNextPlaceholder()
        } else if let cursor {
            tv.setSelectedRange(NSRange(location: shifted.location + cursor, length: 0))
        } else {
            tv.setSelectedRange(NSRange(location: NSMaxRange(shifted), length: 0))
        }
        // Trigger follow-up completion after accepting a path segment.
        if text.hasSuffix("::") { request(explicit: true) }
    }

    private func updateDocumentation() {
        let row = tableView.selectedRow
        guard row >= 0, row < filtered.count else { docField.stringValue = ""; return }
        let item = filtered[row].item
        setDoc(for: item)
        guard item.documentation == nil, AppSettings.shared.showDocumentationInCompletions else { return }
        resolveTask?.cancel()
        let gen = generation
        resolveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self, !Task.isCancelled, gen == self.generation, let ws = self.document.workspace else { return }
            let resolved = await ws.lsp.resolve(item, in: self.document)
            guard !Task.isCancelled, gen == self.generation else { return }
            if let idx = self.filtered.firstIndex(where: { $0.item.id == item.id }) {
                self.filtered[idx].item = resolved
                if let ai = self.allItems.firstIndex(where: { $0.id == item.id }) { self.allItems[ai] = resolved }
                if self.tableView.selectedRow == idx { self.setDoc(for: resolved) }
            }
        }
    }

    private func setDoc(for item: CompletionItem) {
        let attr = NSMutableAttributedString()
        if let detail = item.detail, !detail.isEmpty {
            attr.append(NSAttributedString(string: detail + "\n", attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor]))
        }
        if let doc = item.documentation {
            let summary = MarkdownSummary.firstParagraph(doc)
            attr.append(NSAttributedString(string: summary, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        docField.attributedStringValue = attr
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("completionCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? CompletionCellView) ?? CompletionCellView()
        cell.identifier = id
        cell.configure(filtered[row].item, matched: filtered[row].match.indices)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateDocumentation()
    }
}

final class CompletionCellView: NSTableCellView {
    private let badge = NSTextField(labelWithString: "")
    private let badgeBox = NSView()
    private let typeLabel = NSTextField(labelWithString: "")
    private let nameLabel = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        badgeBox.wantsLayer = true
        badgeBox.layer?.cornerRadius = 3.5
        badge.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        badge.textColor = .white
        badge.alignment = .center
        typeLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        typeLabel.textColor = .secondaryLabelColor
        typeLabel.alignment = .right
        typeLabel.lineBreakMode = .byTruncatingHead
        nameLabel.lineBreakMode = .byTruncatingTail
        for v in [badgeBox, typeLabel, nameLabel] { addSubview(v) }
        badgeBox.addSubview(badge)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        typeLabel.frame = NSRect(x: 8, y: (h - 15) / 2, width: CompletionController.typeColumnWidth, height: 15)
        badgeBox.frame = NSRect(x: CompletionController.typeColumnWidth + 14, y: (h - 16) / 2, width: 16, height: 16)
        badge.frame = NSRect(x: 0, y: 1, width: 16, height: 14)
        let nx = badgeBox.frame.maxX + 6
        nameLabel.frame = NSRect(x: nx, y: (h - 16) / 2, width: bounds.width - nx - 8, height: 16)
    }

    func configure(_ item: CompletionItem, matched: [Int]) {
        let (letter, color) = item.badge
        badge.stringValue = letter
        badge.font = NSFont.systemFont(ofSize: letter.count > 1 ? 8 : 10, weight: .bold)
        badgeBox.layer?.backgroundColor = NSColor(color).cgColor
        var type = item.detail ?? ""
        if let arrow = type.range(of: "-> ", options: .backwards) { type = String(type[arrow.upperBound...]) }
        else if item.kind == 2 || item.kind == 3 { type = "()" }
        typeLabel.stringValue = type.count > 40 ? "…" + type.suffix(39) : type
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let bold = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
        let title = item.label + (item.labelDetail ?? "")
        let attr = NSMutableAttributedString(string: title, attributes: [.font: font, .foregroundColor: item.deprecated ? NSColor.tertiaryLabelColor : NSColor.labelColor])
        if item.deprecated { attr.addAttribute(.strikethroughStyle, value: 1, range: NSRange(location: 0, length: (item.label as NSString).length)) }
        let labelLen = (item.label as NSString).length
        for idx in matched where idx < labelLen {
            attr.addAttribute(.font, value: bold, range: NSRange(location: idx, length: 1))
        }
        nameLabel.attributedStringValue = attr
    }
}

enum MarkdownSummary {
    static func firstParagraph(_ markdown: String) -> String {
        var lines: [String] = []
        var inFence = false
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inFence.toggle(); continue }
            if inFence { continue }
            if line == "---" { continue }
            if line.isEmpty { if !lines.isEmpty { break } else { continue } }
            lines.append(line)
        }
        return lines.joined(separator: " ").replacingOccurrences(of: "`", with: "")
    }
}

import AppKit
import SwiftUI

/// State of Xcode's in-editor find/replace bar (⌘F / ⌥⌘F) for one editor pane.
@MainActor
@Observable
final class FindBarModel {
    enum Mode: String, CaseIterable { case find = "Find", replace = "Replace" }

    var paneID: UUID?
    var mode: Mode = .find
    var query = "" { didSet { if query != oldValue { update(resetCurrent: true) } } }
    var replacement = ""
    var ignoreCase = true { didSet { if ignoreCase != oldValue { update(resetCurrent: true) } } }
    var matching: FindModel.Matching = .containing { didSet { if matching != oldValue { update(resetCurrent: true) } } }
    var useRegex = false { didSet { if useRegex != oldValue { update(resetCurrent: true) } } }
    private(set) var matches: [NSRange] = []
    private(set) var current: Int?
    var focusToken = 0
    @ObservationIgnored weak var workspace: Workspace?
    @ObservationIgnored private weak var highlightedView: CodeTextView?

    static let matchColor = NSColor.dynamic(light: 0xFFE869, dark: 0x7A6A1F, lightAlpha: 0.75, darkAlpha: 0.75, name: "rx.findMatch")

    var isVisible: Bool { paneID != nil }

    var statusText: String {
        if query.isEmpty { return "" }
        if regex() == nil { return "Invalid pattern" }
        if matches.isEmpty { return "No matches" }
        if let current { return "\(current + 1) of \(matches.count)" }
        return "\(matches.count) matches"
    }

    var document: EditorDocument? {
        guard let ws = workspace, let paneID, let tab = ws.pane(paneID)?.activeTab, case .file(let url) = tab.content else { return nil }
        return ws.documents[url]
    }

    var textView: CodeTextView? {
        guard let paneID, let doc = document else { return nil }
        return doc.makeEditorView(pane: paneID).textView
    }

    func show(in pane: UUID, replace: Bool) {
        if paneID != pane { clearHighlights() }
        paneID = pane
        mode = replace ? .replace : .find
        if let tv = textView {
            let sel = tv.selectedRange()
            if sel.length > 0 && sel.length < 200 {
                let text = tv.nsText.substring(with: sel)
                if !text.contains("\n") { query = text }
            }
        }
        update(resetCurrent: true)
        focusToken += 1
    }

    func hide() {
        clearHighlights()
        let tv = textView
        paneID = nil
        matches = []
        current = nil
        if let tv { tv.window?.makeFirstResponder(tv) }
    }

    func useSelection() {
        guard let tv = textView ?? workspace?.activeDocument?.textView else { return }
        let sel = tv.selectedRange()
        guard sel.length > 0 else { return }
        query = tv.nsText.substring(with: sel)
    }

    func regex() -> NSRegularExpression? {
        guard !query.isEmpty else { return nil }
        var pattern = useRegex ? query : NSRegularExpression.escapedPattern(for: query)
        if !useRegex {
            switch matching {
            case .containing: break
            case .matchingWord: pattern = "\\b" + pattern + "\\b"
            case .startingWith: pattern = "\\b" + pattern
            case .endingWith: pattern = pattern + "\\b"
            }
        }
        return try? NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : [])
    }

    /// Recompute matches and highlights (also called when the document changes).
    func update(resetCurrent: Bool = false) {
        guard isVisible, let tv = textView else { matches = []; current = nil; return }
        let text = tv.nsText
        if let re = regex() {
            matches = re.matches(in: text as String, range: NSRange(location: 0, length: text.length))
                .map(\.range).filter { $0.length > 0 }
        } else {
            matches = []
        }
        if resetCurrent || current == nil || current! >= matches.count {
            let caret = tv.selectedRange().location
            current = matches.isEmpty ? nil : (matches.firstIndex { $0.location >= caret } ?? 0)
        }
        highlight(tv)
    }

    private func highlight(_ tv: CodeTextView) {
        clearHighlights()
        guard let lm = tv.layoutManager else { return }
        for r in matches.prefix(5000) {
            lm.addTemporaryAttribute(.backgroundColor, value: Self.matchColor, forCharacterRange: r)
        }
        highlightedView = tv
    }

    private func clearHighlights() {
        guard let tv = highlightedView, let lm = tv.layoutManager else { return }
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: tv.nsText.length))
        highlightedView = nil
    }

    func next() { step(1) }
    func previous() { step(-1) }

    private func step(_ delta: Int) {
        if matches.isEmpty { update(resetCurrent: true) }
        guard !matches.isEmpty, let tv = textView else { NSSound.beep(); return }
        let caret = tv.selectedRange()
        let index: Int
        if let current, matches[current] == caret {
            index = (current + delta + matches.count) % matches.count
        } else if delta > 0 {
            index = matches.firstIndex { $0.location >= NSMaxRange(caret) } ?? 0
        } else {
            index = matches.lastIndex { NSMaxRange($0) <= caret.location } ?? matches.count - 1
        }
        current = index
        select(matches[index], in: tv)
    }

    private func select(_ range: NSRange, in tv: CodeTextView) {
        tv.clearExtraCursors()
        tv.setSelectedRange(range)
        tv.scrollToCenter(range)
        tv.showFindIndicator(for: range)
    }

    private func replacementText(for range: NSRange, in text: NSString) -> String {
        guard useRegex, let re = regex() else { return replacement }
        let original = text.substring(with: range)
        return re.stringByReplacingMatches(in: original, range: NSRange(location: 0, length: (original as NSString).length), withTemplate: replacement)
    }

    /// Replace the selected match, then select the next one.
    func replaceCurrent() {
        guard let tv = textView else { return }
        let sel = tv.selectedRange()
        guard matches.contains(sel) else { next(); return }
        let new = replacementText(for: sel, in: tv.nsText)
        tv.replace(sel, with: new, selecting: NSRange(location: sel.location + (new as NSString).length, length: 0))
        update()
        next()
    }

    func replaceAll() {
        guard let tv = textView, !matches.isEmpty else { NSSound.beep(); return }
        let text = tv.nsText
        let ranges = matches
        let strings = ranges.map { replacementText(for: $0, in: text) }
        guard tv.shouldChangeText(inRanges: ranges.map { NSValue(range: $0) }, replacementStrings: strings) else { return }
        tv.textStorage?.beginEditing()
        for (r, s) in zip(ranges, strings).reversed() {
            tv.textStorage?.replaceCharacters(in: r, with: NSAttributedString(string: s, attributes: tv.typingAttributes))
        }
        tv.textStorage?.endEditing()
        tv.didChangeText()
        update(resetCurrent: true)
    }
}

struct FindBarView: View {
    @Environment(Workspace.self) private var ws
    @FocusState private var focus: Field?
    enum Field { case query, replacement }

    var body: some View {
        @Bindable var model = ws.findBar
        HStack(alignment: .top, spacing: 8) {
            Menu(model.mode.rawValue) {
                ForEach(FindBarModel.Mode.allCases, id: \.self) { m in Button(m.rawValue) { model.mode = m } }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(width: 70, alignment: .leading)
            .padding(.top, 3)
            VStack(spacing: 5) {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Menu {
                            Toggle("Ignore Case", isOn: $model.ignoreCase)
                            Toggle("Regular Expression", isOn: $model.useRegex)
                        } label: { Label("Find Options", systemImage: "magnifyingglass").labelStyle(.iconOnly) }
                            .iconHelp("Find Options")
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.visible)
                            .fixedSize()
                        TextField("Find", text: $model.query)
                            .textFieldStyle(.plain)
                            .focused($focus, equals: .query)
                            .onSubmit { model.next() }
                            .onKeyPress(.return, phases: .down) { press in
                                if press.modifiers.contains(.shift) { model.previous(); return .handled }
                                return .ignored
                            }
                            .onExitCommand { model.hide() }
                        Text(model.statusText).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
                    ControlGroup {
                        Button { model.previous() } label: { Image(systemName: "chevron.left") }
                            .iconHelp("Find Previous (⇧⌘G)")
                        Button { model.next() } label: { Image(systemName: "chevron.right") }
                            .iconHelp("Find Next (⌘G)")
                    }
                    .frame(width: 56)
                    Toggle(isOn: Binding(get: { !model.ignoreCase }, set: { model.ignoreCase = !$0 })) { Text("Aa") }
                        .toggleStyle(.button)
                        .iconHelp(model.ignoreCase ? "Ignoring Case" : "Matching Case")
                    Menu(model.useRegex ? "Regex" : model.matching.rawValue) {
                        ForEach(FindModel.Matching.allCases) { m in
                            Button(m.rawValue) { model.useRegex = false; model.matching = m }
                        }
                        Divider()
                        Button("Regular Expression") { model.useRegex = true }
                    }
                    .fixedSize()
                    Button("Done") { model.hide() }
                }
                if model.mode == .replace {
                    HStack(spacing: 6) {
                        TextField("Replace", text: $model.replacement)
                            .textFieldStyle(.roundedBorder)
                            .focused($focus, equals: .replacement)
                            .onSubmit { model.replaceCurrent() }
                            .onExitCommand { model.hide() }
                        Button("Replace") { model.replaceCurrent() }
                            .disabled(model.matches.isEmpty)
                        Button("All") { model.replaceAll() }
                            .disabled(model.matches.isEmpty)
                    }
                }
            }
        }
        .font(.system(size: 12))
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
        .onAppear { focus = .query }
        .onChange(of: model.focusToken) { _, _ in focus = .query }
        .onChange(of: model.document?.id) { _, _ in model.update(resetCurrent: true) }
    }
}

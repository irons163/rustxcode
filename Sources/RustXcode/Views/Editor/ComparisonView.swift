import SwiftUI
import AppKit

/// Xcode's Code Review / comparison mode: HEAD on the left, local changes on the right.
struct ComparisonView: View {
    @Environment(Workspace.self) private var ws
    let url: URL
    /// Key of this tab's own editor view of the document.
    let editorKey: UUID
    @State private var old = ""
    @State private var new = ""
    @State private var removed: Set<Int> = []
    @State private var added: Set<Int> = []
    @State private var headCommit: GitCommit?
    @State private var loaded = false
    @State private var changeIndex = -1
    @State private var scrollRequest: (line: Int, token: Int) = (0, 0)
    @State private var syncTarget = ScrollSync()

    private var changeLines: [Int] {
        // First line of each run of added lines (fall back to removed when nothing was added).
        let lines = (added.isEmpty ? removed : added).sorted()
        return lines.enumerated().compactMap { i, l in i == 0 || lines[i - 1] != l - 1 ? l : nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.left.arrow.right.square").foregroundStyle(.secondary)
                Text(url.lastPathComponent).fontWeight(.semibold)
                Text("\(changeLines.count) change\(changeLines.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                Spacer()
                ControlGroup {
                    Button { jump(-1) } label: { Image(systemName: "chevron.up") }.iconHelp("Previous Change")
                    Button { jump(1) } label: { Image(systemName: "chevron.down") }.iconHelp("Next Change")
                }
                .frame(width: 60)
                .disabled(changeLines.isEmpty)
                Button("Done") { if let tab = ws.activeTab { ws.closeTab(tab.id) } }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(.bar)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    header(headCommit.map { "HEAD · \($0.shortHash) · \($0.message)" } ?? "HEAD", color: Color.xcodeError)
                    DiffTextView(text: old, language: SourceLanguage(url: url), highlighted: removed,
                                 tint: NSColor.systemRed.withAlphaComponent(0.16), sync: syncTarget, side: .left, scrollRequest: nil)
                }
                Divider()
                VStack(spacing: 0) {
                    header("Local Changes", color: .green)
                    if let doc = ws.documents[url], doc.loadError == nil {
                        ComparisonEditor(document: doc, editorKey: editorKey, sync: syncTarget, scrollRequest: scrollRequest)
                    } else {
                        DiffTextView(text: new, language: SourceLanguage(url: url), highlighted: added,
                                     tint: Self.addedTint, sync: syncTarget, side: .right, scrollRequest: scrollRequest)
                    }
                }
            }
            .overlay { if !loaded { ProgressView() } }
        }
        .task(id: url) { await load() }
        .task(id: ws.documents[url]?.version) {
            // Update the differences once typing pauses.
            guard loaded, (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            await updateDiff()
        }
    }

    private static let addedTint = NSColor.systemGreen.withAlphaComponent(0.16)

    private func header(_ title: String, color: Color) -> some View {
        HStack {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).lineLimit(1).truncationMode(.tail)
            Spacer()
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(Color(nsColor: EditorTheme.background))
    }

    private func load() async {
        // Compare with the editor's line endings, so CRLF files don't show every line as changed.
        old = (await ws.git.headContent(url) ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        headCommit = await ws.git.log(arguments: ["-n", "1"], path: url).first
        await updateDiff()
        loaded = true
        if !changeLines.isEmpty { changeIndex = -1; jump(1) }
    }

    private func updateDiff() async {
        let doc = ws.documents[url]
        let version = doc?.version
        let text = doc?.text ?? (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let diff = await ws.git.diffLines(old: old, new: text)
        guard !Task.isCancelled, doc?.version == version else { return }     // edited meanwhile
        new = text
        (removed, added) = diff
        doc?.lineTints[editorKey] = Dictionary(uniqueKeysWithValues: added.map { ($0, Self.addedTint) })
    }

    private func jump(_ delta: Int) {
        let lines = changeLines
        guard !lines.isEmpty else { return }
        changeIndex = (changeIndex + delta + lines.count) % lines.count
        scrollRequest = (lines[changeIndex], scrollRequest.token + 1)
    }
}

/// Keeps both sides of the comparison scrolled together.
final class ScrollSync {
    weak var left: NSScrollView?
    weak var right: NSScrollView?
    private var syncing = false

    func scrolled(_ source: NSScrollView) {
        guard !syncing, let other = source === left ? right : left, let docA = source.documentView, let docB = other.documentView else { return }
        syncing = true
        let rangeA = max(1, docA.bounds.height - source.contentView.bounds.height)
        let rangeB = max(0, docB.bounds.height - other.contentView.bounds.height)
        let fraction = source.contentView.bounds.minY / rangeA
        other.contentView.scroll(to: NSPoint(x: other.contentView.bounds.minX, y: max(0, fraction * rangeB)))
        other.reflectScrolledClipView(other.contentView)
        syncing = false
    }
}

/// The editable side of the comparison: another view of the open document, sharing its text and undo.
struct ComparisonEditor: NSViewRepresentable {
    let document: EditorDocument
    let editorKey: UUID
    let sync: ScrollSync
    let scrollRequest: (line: Int, token: Int)

    final class Coordinator {
        var lastToken = 0
        var observer: NSObjectProtocol?
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> EditorHostView {
        let scroll = document.makeEditorView(pane: editorKey).scrollView
        sync.right = scroll
        context.coordinator.observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak scroll, sync] _ in
            MainActor.assumeIsolated { if let scroll { sync.scrolled(scroll) } }
        }
        return EditorHostView()
    }

    func updateNSView(_ host: EditorHostView, context: Context) {
        let view = document.makeEditorView(pane: editorKey)
        host.show(view)
        guard scrollRequest.token != context.coordinator.lastToken else { return }
        context.coordinator.lastToken = scrollRequest.token
        let line = scrollRequest.line
        DispatchQueue.main.async { view.textView.goToLine(line) }
    }
}

/// A read-only code view with whole-line tints (reuses the editor and its gutter).
struct DiffTextView: NSViewRepresentable {
    enum Side { case left, right }
    let text: String
    let language: SourceLanguage
    let highlighted: Set<Int>
    let tint: NSColor
    let sync: ScrollSync
    let side: Side
    let scrollRequest: (line: Int, token: Int)?

    final class Coordinator {
        var storage = NSTextStorage()
        var textView: CodeTextView?
        var lastText: String?
        var lastToken = -1
        var observer: NSObjectProtocol?
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let (scroll, tv) = CodeTextView.make(storage: context.coordinator.storage)
        tv.isEditable = false
        tv.language = language
        let gutter = GutterView(textView: tv)
        scroll.verticalRulerView = gutter
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        context.coordinator.textView = tv
        if side == .left { sync.left = scroll } else { sync.right = scroll }
        context.coordinator.observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak scroll, sync] _ in
            MainActor.assumeIsolated {
                guard let scroll else { return }
                sync.scrolled(scroll)
                (scroll.verticalRulerView as? GutterView)?.needsDisplay = true
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = context.coordinator.textView else { return }
        if context.coordinator.lastText != text {
            context.coordinator.lastText = text
            let storage = context.coordinator.storage
            storage.setAttributedString(NSAttributedString(string: text))
            let highlighter = SyntaxHighlighter(language: language)
            highlighter.highlightAll(storage)
            tv.lineIndex = LineIndex(storage.string as NSString)
            (scroll.verticalRulerView as? GutterView)?.updateThickness()
        }
        var backgrounds: [Int: NSColor] = [:]
        for line in highlighted { backgrounds[line] = tint }
        tv.lineBackgrounds = backgrounds
        if let req = scrollRequest, req.token != context.coordinator.lastToken {
            context.coordinator.lastToken = req.token
            DispatchQueue.main.async { tv.goToLine(req.line) }
        }
        scroll.verticalRulerView?.needsDisplay = true
    }
}

/// Commit details shown when clicking an author block.
struct CommitPopoverView: View {
    @Environment(Workspace.self) private var ws
    let line: BlameLine
    let url: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(line.summary).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle").foregroundStyle(.secondary)
                Text(line.author)
                if let d = line.date { Text("·").foregroundStyle(.tertiary); Text(d.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary) }
            }
            .font(.system(size: 11))
            if !line.isUncommitted {
                Text(line.sha).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Divider()
            HStack {
                if !line.isUncommitted {
                    Button("Copy Commit Hash") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(line.sha, forType: .string)
                    }
                }
                Spacer()
                Button("Show Code Review") { ws.closePopover(); ws.openComparison(url) }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: 340)
    }
}

/// Xcode's Coverage report: per-file line coverage with bars.
struct CoverageReportView: View {
    @Environment(Workspace.self) private var ws
    @State private var filter = ""

    var body: some View {
        let files = ws.coverage.values
            .filter { filter.isEmpty || $0.url.lastPathComponent.localizedCaseInsensitiveContains(filter) }
            .sorted { $0.url.path < $1.url.path }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "chart.bar.xaxis").foregroundStyle(.secondary)
                Text("Code Coverage").font(.headline)
                Text("\(Int((LCOV.totalFraction(Array(ws.coverage.values)) * 100).rounded()))% of lines").foregroundStyle(.secondary)
                Spacer()
                TextField("Filter", text: $filter).textFieldStyle(.roundedBorder).frame(width: 180)
            }
            .padding(10)
            Divider()
            if files.isEmpty {
                EmptyStateView(title: "No Coverage Data", subtitle: "Enable Code Coverage in Edit Scheme… › Test, then run tests (⌘U).")
            } else {
                List(files) { f in
                    HStack(spacing: 8) {
                        FileIcon(url: f.url)
                        Text(f.url.relativePath(from: ws.rootURL)).lineLimit(1)
                        Spacer()
                        CoverageBar(fraction: f.fraction).frame(width: 140, height: 8)
                        Text("\(Int((f.fraction * 100).rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                        Text("\(f.coveredLines)/\(f.executableLines)").font(.system(size: 10)).foregroundStyle(.secondary)
                            .monospacedDigit().frame(width: 60, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { ws.openFile(f.url, permanent: true) }
                }
            }
        }
    }
}

struct CoverageBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(nsColor: NSColor(hex: 0xE5483E, alpha: 0.35)))
                Capsule().fill(Color(nsColor: NSColor(hex: 0x34B35A))).frame(width: geo.size.width * fraction)
            }
        }
    }
}

import SwiftUI
import AppKit

/// The editor area: one or more Xcode-style editors (split on right or below).
struct EditorArea: View {
    @Environment(Workspace.self) private var ws
    @State private var noticeDismissed = false

    var body: some View {
        VStack(spacing: 0) {
            if ws.lsp.needsInstall && !noticeDismissed {
                NoticeBar(dismissed: $noticeDismissed)
                Divider()
            }
            if ws.panes.count <= 1, let pane = ws.panes.first {
                EditorPaneView(paneID: pane.id)
            } else {
                EditorSplitView()
            }
        }
        .background(Color(nsColor: EditorTheme.background))
    }
}

/// Lays out the editor panes with draggable dividers.
struct EditorSplitView: View {
    @Environment(Workspace.self) private var ws
    @State private var dragStart: [CGFloat]?

    var body: some View {
        GeometryReader { geo in
            let horizontal = ws.splitAxis == .horizontal
            let total = horizontal ? geo.size.width : geo.size.height
            let count = ws.panes.count
            let weights = ws.paneWeights.count == count ? ws.paneWeights : Array(repeating: 1, count: count)
            let sum = max(0.001, weights.reduce(0, +))
            let available = max(0, total - CGFloat(count - 1))
            let layout = AnyLayout(horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0)))
            layout {
                ForEach(Array(ws.panes.enumerated()), id: \.element.id) { index, pane in
                    let size = available * weights[index] / sum
                    EditorPaneView(paneID: pane.id)
                        .frame(width: horizontal ? size : nil, height: horizontal ? nil : size)
                    if index < count - 1 {
                        divider(after: index, horizontal: horizontal, available: available, weights: weights, sum: sum)
                    }
                }
            }
        }
    }

    private func divider(after index: Int, horizontal: Bool, available: CGFloat, weights: [CGFloat], sum: CGFloat) -> some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: horizontal ? 1 : nil, height: horizontal ? nil : 1)
            .overlay(
                Color.clear
                    .frame(width: horizontal ? 8 : nil, height: horizontal ? nil : 8)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { (horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
                    }
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            if dragStart == nil { dragStart = weights }
                            guard var w = dragStart, available > 0 else { return }
                            let delta = (horizontal ? value.translation.width : value.translation.height) / available * sum
                            let minWeight = 160 / available * sum
                            let pair = w[index] + w[index + 1]
                            w[index] = min(max(minWeight, w[index] + delta), pair - minWeight)
                            w[index + 1] = pair - w[index]
                            ws.paneWeights = w
                        }
                        .onEnded { _ in dragStart = nil })
            )
    }
}

/// One editor: its tab bar, jump bar and content.
struct EditorPaneView: View {
    @Environment(Workspace.self) private var ws
    let paneID: UUID

    var body: some View {
        let pane = ws.pane(paneID) ?? EditorPane(id: paneID)
        let isActive = paneID == ws.activePaneID
        VStack(spacing: 0) {
            if !pane.tabs.isEmpty || ws.panes.count > 1 {
                EditorTabBar(pane: pane, isActivePane: isActive)
                Divider()
            }
            if let tab = pane.activeTab {
                switch tab.content {
                case .file(let url):
                    if let doc = ws.documents[url] {
                        JumpBar(document: doc, isActivePane: isActive, paneID: paneID)
                        Divider()
                        if ws.findBar.paneID == paneID {
                            FindBarView()
                            Divider()
                        }
                        if let error = doc.loadError {
                            EmptyStateView(title: "Can’t Open File", subtitle: error)
                        } else {
                            CodeEditorView(document: doc, paneID: paneID)
                                .overlay(alignment: .top) {
                                    if ws.showGoToLine && isActive { GoToLineView(document: doc).padding(.top, 8) }
                                }
                        }
                    } else {
                        EmptyStateView(title: "File Not Found", subtitle: url.path)
                    }
                case .project:
                    ProjectEditorView()
                case .report(let id):
                    if let report = ws.build.reports.first(where: { $0.id == id }) {
                        if report.kind == .coverage { CoverageReportView() } else { ReportLogView(report: report) }
                    } else {
                        EmptyStateView(title: "Report Unavailable")
                    }
                case .comparison(let url):
                    ComparisonView(url: url, editorKey: tab.id).id(tab.id)
                }
            } else {
                NoEditorView()
                    .simultaneousGesture(TapGesture().onEnded { ws.activePaneID = paneID })
            }
        }
    }
}

/// Xcode-style info bar shown above the editor (e.g. a missing toolchain component).
struct NoticeBar: View {
    @Environment(Workspace.self) private var ws
    @Binding var dismissed: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill").foregroundStyle(Color.accentColor)
            Text("rust-analyzer isn't installed. Code completion, Quick Help, Jump to Definition and live issues need it.")
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            if ws.lsp.isInstalling {
                ProgressView().controlSize(.small)
                Text("Installing…").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                if let m = ws.lsp.lastMessage, !m.isEmpty { Text(m).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                Button("Install") { ws.lsp.installRustAnalyzer() }
                    .controlSize(.small)
                    .help("Runs `rustup component add rust-analyzer`")
            }
            Button { dismissed = true } label: { Image(systemName: "xmark") }.iconHelp("Dismiss")
                .buttonStyle(.borderless)
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(0.08))
    }
}

struct NoEditorView: View {
    @Environment(Workspace.self) private var ws
    var body: some View {
        VStack(spacing: 10) {
            Text("No Editor")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(.tertiary)
            Text("Select a file in the Project navigator or press ⇧⌘O to Open Quickly.")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { ws.showOpenQuickly = true }
    }
}

// MARK: - Tabs

struct EditorTabBar: View {
    @Environment(Workspace.self) private var ws
    let pane: EditorPane
    let isActivePane: Bool

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(pane.tabs) { tab in
                        EditorTabView(tab: tab, paneID: pane.id, isActive: tab.id == pane.activeTabID, isActivePane: isActivePane)
                        Divider().frame(height: 16)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                EditorOptionsMenu()
                Button {
                    let below = NSEvent.modifierFlags.contains(.option)
                    ws.addEditor(axis: below ? .vertical : .horizontal, after: pane.id)
                } label: {
                    Image(systemName: ws.splitAxis == .vertical && ws.panes.count > 1 ? "rectangle.split.1x2" : "rectangle.split.2x1")
                }
                .buttonStyle(.borderless)
                .iconHelp("Add Editor on Right (⌃⌘T). Option-click to add an editor below (⌃⌥⌘T).")
                if ws.panes.count > 1 {
                    Button { ws.closeEditor(pane.id) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .iconHelp("Close This Editor (⌃⇧⌘W)")
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 28)
        .background(.bar)
        .opacity(isActivePane || ws.panes.count == 1 ? 1 : 0.75)
    }
}

struct EditorTabView: View {
    @Environment(Workspace.self) private var ws
    let tab: EditorTab
    let paneID: UUID
    let isActive: Bool
    let isActivePane: Bool
    @State private var hover = false

    private var title: String {
        switch tab.content {
        case .file(let url): return url.lastPathComponent
        case .project: return ws.name
        case .report(let id): return ws.build.reports.first { $0.id == id }?.title ?? "Report"
        case .comparison(let url): return "\(url.lastPathComponent) (Changes)"
        }
    }

    private var isDirty: Bool {
        if let url = tab.content.documentURL { return ws.documents[url]?.isDirty ?? false }
        return false
    }

    var body: some View {
        HStack(spacing: 5) {
            ZStack {
                if hover || isDirty {
                    Button { ws.closeTab(tab.id) } label: {
                        Image(systemName: hover ? "xmark" : "circle.fill")
                            .font(.system(size: hover ? 9 : 6, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, height: 14)
                            .background(hover ? RoundedRectangle(cornerRadius: 3).fill(.quaternary) : nil)
                    }
                    .buttonStyle(.plain)
                    .iconHelp("Close Tab")
                }
            }
            .frame(width: 14)
            icon
            Text(title)
                .italic(tab.isPreview)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.system(size: 12))
                .foregroundStyle(isActive ? .primary : .secondary)
            Spacer(minLength: 14)
        }
        .padding(.leading, 6)
        .frame(minWidth: 110, idealWidth: 180, maxWidth: 240, maxHeight: .infinity)
        .background(isActive ? Color(nsColor: EditorTheme.background) : Color.clear)
        .overlay(alignment: .bottom) {
            if isActive && isActivePane { Rectangle().fill(Color.accentColor.opacity(0.9)).frame(height: 1.5) }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { ws.makeTabPermanent(tab.id) }
        .onTapGesture { ws.activateTab(tab.id, in: paneID) }
        .contextMenu {
            Button("Close Tab") { ws.closeTab(tab.id) }
            Button("Close Other Tabs") { ws.closeOtherTabs(tab.id) }
            if tab.isPreview { Button("Keep Open") { ws.makeTabPermanent(tab.id) } }
            Divider()
            Button("Open in New Editor on Right") { ws.activateTab(tab.id, in: paneID); ws.addEditor(axis: .horizontal, after: paneID) }
            Button("Open in New Editor Below") { ws.activateTab(tab.id, in: paneID); ws.addEditor(axis: .vertical, after: paneID) }
            if case .file(let url) = tab.content {
                Divider()
                Button("Reveal in Project Navigator") { ws.revealInNavigator(url) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }

    @ViewBuilder private var icon: some View {
        switch tab.content {
        case .file(let url): FileIcon(url: url, size: 12)
        case .project: FileIcon(url: ws.rootURL, isDirectory: true, isRoot: true, size: 12)
        case .report: Image(systemName: "text.bubble").font(.system(size: 11)).foregroundStyle(.secondary)
        case .comparison: Image(systemName: "arrow.left.arrow.right.square").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

struct EditorOptionsMenu: View {
    @Bindable private var settings = AppSettings.shared
    var body: some View {
        Menu {
            Toggle("Minimap", isOn: $settings.showMinimap)
            Toggle("Authors", isOn: $settings.showAuthors)
            Toggle("Wrap Lines", isOn: $settings.wrapLines)
            Toggle("Line Numbers", isOn: $settings.showLineNumbers)
            Toggle("Highlight Current Line", isOn: $settings.highlightCurrentLine)
            Toggle("Page Guide", isOn: $settings.showPageGuide)
            Toggle("Show Live Issues", isOn: $settings.showLiveIssues)
            Divider()
            Button("Increase Font Size") { settings.increaseFontSize() }
            Button("Decrease Font Size") { settings.decreaseFontSize() }
        } label: {
            Label("Adjust Editor Options", systemImage: "line.3.horizontal").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .iconHelp("Adjust Editor Options")
    }
}

// MARK: - Jump bar

struct JumpBar: View {
    @Environment(Workspace.self) private var ws
    let document: EditorDocument
    var isActivePane: Bool = true
    var paneID: UUID?

    private var pathComponents: [URL] {
        var comps: [URL] = []
        var u = document.url.deletingLastPathComponent()
        while u.path.hasPrefix(ws.rootURL.path), u.canonical != ws.rootURL {
            comps.insert(u, at: 0)
            u = u.deletingLastPathComponent()
        }
        return comps
    }

    var body: some View {
        @Bindable var ws = ws
        HStack(spacing: 4) {
            Button { ws.goBack() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless).disabled(!ws.canGoBack).iconHelp("Go back (⌃⌘←)")
            Button { ws.goForward() } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless).disabled(!ws.canGoForward).iconHelp("Go forward (⌃⌘→)")
            Divider().frame(height: 14)
            HStack(spacing: 2) {
                Button { ws.openProjectEditor() } label: {
                    HStack(spacing: 3) {
                        FileIcon(url: ws.rootURL, isDirectory: true, isRoot: true, size: 11)
                        Text(ws.name)
                    }
                }
                .buttonStyle(.plain)
                ForEach(pathComponents, id: \.self) { folder in
                    separator
                    folderMenu(folder)
                }
                separator
                fileMenu
                if document.language == .rust || document.language == .markdown {
                    separator
                    symbolComponent
                }
            }
            .font(.system(size: 11))
            Spacer()
            issueNavigation
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(.bar)
    }

    private var separator: some View {
        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
    }

    private func folderMenu(_ folder: URL) -> some View {
        Menu {
            let node = ws.fileTree?.find(folder.canonical)
            ForEach(node?.children ?? []) { child in
                if child.isDirectory {
                    Button { ws.revealInNavigator(child.url) } label: { Label(child.name, systemImage: "folder") }
                } else {
                    Button { ws.openFile(child.url, permanent: true) } label: { Text(child.name) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                FileIcon(url: folder, isDirectory: true, size: 11)
                Text(folder.lastPathComponent)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var fileMenu: some View {
        Menu {
            let siblings = ws.fileTree?.find(document.url.deletingLastPathComponent().canonical)?.children?.filter { !$0.isDirectory } ?? []
            ForEach(siblings) { s in
                Button(s.name) { ws.openFile(s.url, permanent: true) }
            }
        } label: {
            HStack(spacing: 3) {
                FileIcon(url: document.url, size: 11)
                Text(document.name)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var symbolComponent: some View {
        @Bindable var ws = ws
        return Button {
            if let paneID { ws.activePaneID = paneID }
            ws.showDocumentItems = true
        } label: {
            HStack(spacing: 3) {
                if let s = document.symbolPath.last {
                    s.kind.badge.scaleEffect(0.8)
                    Text(s.name + (s.kind == .function || s.kind == .method ? "()" : ""))
                } else {
                    Text("No Selection").foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: isActivePane ? $ws.showDocumentItems : .constant(false), arrowEdge: .bottom) {
            DocumentItemsView(document: document)
                .environment(ws)
        }
    }

    @ViewBuilder private var issueNavigation: some View {
        let issues = ws.issues.issues(for: document.url)
        if !issues.isEmpty {
            let errors = issues.filter { $0.severity == .error }.count
            let warnings = issues.filter { $0.severity == .warning }.count
            HStack(spacing: 4) {
                if errors > 0 {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(Color.xcodeError)
                    Text("\(errors)")
                }
                if warnings > 0 {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.xcodeWarning)
                    Text("\(warnings)")
                }
                Button { ws.jumpToNextIssue(forward: false) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.borderless).iconHelp("Previous issue (⌘\")")
                Button { ws.jumpToNextIssue(forward: true) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless).iconHelp("Next issue (⌘')")
            }
            .font(.system(size: 11))
        }
    }
}

/// ⌃6 "Document Items" list with type-to-filter.
struct DocumentItemsView: View {
    @Environment(Workspace.self) private var ws
    let document: EditorDocument
    @State private var filter = ""
    @FocusState private var focused: Bool

    private var items: [(OutlineSymbol, Int)] {
        var result: [(OutlineSymbol, Int)] = []
        func walk(_ list: [OutlineSymbol], _ depth: Int) {
            for s in list {
                if filter.isEmpty || s.name.localizedCaseInsensitiveContains(filter) { result.append((s, depth)) }
                if s.kind != .enumType && s.kind != .structType { walk(s.children, depth + 1) }
            }
        }
        walk(document.symbols, 0)
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Filter", text: $filter)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .padding(8)
                .onSubmit { if let first = items.first { go(first.0) } }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items, id: \.0.id) { s, depth in
                        Button { go(s) } label: {
                            HStack(spacing: 5) {
                                if s.kind == .mark {
                                    Text(s.name).font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                                } else {
                                    s.kind.badge
                                    Text(s.name).font(.system(size: 12)).lineLimit(1)
                                }
                                Spacer()
                            }
                            .padding(.leading, CGFloat(depth) * 14 + 8)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(document.symbolPath.last?.id == s.id ? Color.accentColor.opacity(0.15) : .clear)
                    }
                }
            }
            .frame(width: 340, height: min(460, CGFloat(max(1, items.count)) * 22 + 10))
        }
        .onAppear { focused = true }
    }

    private func go(_ s: OutlineSymbol) {
        ws.showDocumentItems = false
        document.textView?.setSelectedRange(NSRange(location: s.nameRange.location, length: 0))
        document.textView?.scrollToCenter(s.nameRange)
        document.textView?.window?.makeFirstResponder(document.textView)
    }
}

/// ⌘L "Jump to Line".
struct GoToLineView: View {
    @Environment(Workspace.self) private var ws
    let document: EditorDocument
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.right.to.line").foregroundStyle(.secondary)
            TextField("Line", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .frame(width: 160)
                .focused($focused)
                .onSubmit {
                    let parts = text.split(separator: ":").compactMap { Int($0) }
                    if let line = parts.first {
                        document.textView?.goToLine(line - 1, column: max(0, (parts.count > 1 ? parts[1] : 1) - 1), select: parts.count < 2)
                        document.textView?.window?.makeFirstResponder(document.textView)
                    }
                    ws.showGoToLine = false
                }
                .onExitCommand { ws.showGoToLine = false }
            Text("of \(document.lineCount)").foregroundStyle(.tertiary).font(.system(size: 11))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial).shadow(radius: 8, y: 2))
        .onAppear { focused = true }
    }
}

// MARK: - Editor host

struct CodeEditorView: NSViewRepresentable {
    let document: EditorDocument
    var paneID: UUID = EditorDocument.defaultPane

    func makeNSView(context: Context) -> EditorHostView { EditorHostView() }

    func updateNSView(_ host: EditorHostView, context: Context) {
        host.show(document.makeEditorView(pane: paneID))
    }
}

/// Hosts a document's (long-lived) editor view. When SwiftUI rebuilds the editor area (e.g. a split
/// editor closes) a new host appears while the old one is still being torn down; only a host that is
/// on screen may take the editor view, and it re-claims it whenever it lays out.
final class EditorHostView: NSView {
    private weak var content: NSView?
    private var observer: NSObjectProtocol?
    private static let reclaim = Notification.Name("RXEditorHostReclaim")

    override init(frame: NSRect) {
        super.init(frame: frame)
        observer = NotificationCenter.default.addObserver(forName: Self.reclaim, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let view = note.object as? NSView, view === self.content, self.window != nil else { return }
                self.attachIfPossible()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // Leaving the window: release the editor so the host that replaced us can take it.
        if newWindow == nil, let view = content, view.superview === self {
            view.removeFromSuperview()
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.reclaim, object: view) }
        }
    }

    func show(_ view: NSView) {
        content = view
        attachIfPossible()
    }

    private func attachIfPossible() {
        guard let view = content, view.superview !== self else { return }
        if window == nil, view.superview?.window != nil { return }
        subviews.forEach { $0.removeFromSuperview() }
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { attachIfPossible() }
    }

    override func layout() {
        super.layout()
        if window != nil { attachIfPossible() }
        if let content, content.superview === self { content.frame = bounds }
    }
}

// MARK: - Report log

struct ReportLogView: View {
    let report: BuildReport

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: report.symbol)
                Text(report.title).font(.headline)
                Text(report.date.xcodeTimestamp).foregroundStyle(.secondary)
                Spacer()
                if report.errorCount > 0 { Label("\(report.errorCount)", systemImage: "xmark.octagon.fill").foregroundStyle(Color.xcodeError) }
                if report.warningCount > 0 { Label("\(report.warningCount)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.xcodeWarning) }
                Text(report.statusText)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Capsule().fill(report.result == .failed ? Color.xcodeError.opacity(0.2) : Color.green.opacity(0.15)))
            }
            .padding(10)
            Divider()
            LogTextView(text: report.log, revision: report.revision)
        }
    }
}

struct LogTextView: NSViewRepresentable {
    let text: NSAttributedString
    let revision: Int

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.isRichText = true
        tv.textContainerInset = NSSize(width: 8, height: 8)
        tv.backgroundColor = EditorTheme.background
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        if context.coordinator.revision != revision {
            context.coordinator.revision = revision
            let atBottom = scroll.contentView.bounds.maxY >= tv.bounds.height - 20
            tv.textStorage?.setAttributedString(text)
            if atBottom { tv.scrollToEndOfDocument(nil) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var revision = -1 }
}

// MARK: - Popovers

struct QuickHelpPopoverView: View {
    let symbol: String
    let markdown: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(symbol).font(.system(size: 13, weight: .semibold))
                Divider()
                MarkdownView(markdown: markdown)
            }
            .padding(14)
            .frame(width: 480, alignment: .leading)
        }
        .frame(maxHeight: 420)
    }
}

struct IssuePopoverView: View {
    @Environment(Workspace.self) private var ws
    let issues: [Issue]
    let document: EditorDocument
    @State private var actions: [JSON] = []
    @State private var actionsVersion = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(issues) { issue in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: issue.severity.symbol).foregroundStyle(issue.severity.color)
                        Text(issue.message).font(.system(size: 12, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if let code = issue.code {
                            Text(code).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(Array(issue.notes.prefix(6).enumerated()), id: \.offset) { _, note in
                        Text(note).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(issue.fixIts) { fix in
                        HStack {
                            Image(systemName: "wrench.adjustable").foregroundStyle(.secondary)
                            Text(fix.title).font(.system(size: 11)).lineLimit(2)
                            Spacer()
                            Button("Fix") { ws.applyFixIt(fix) }.controlSize(.small).buttonStyle(.borderedProminent)
                                .disabled(!ws.canApply(fix))
                                .help(ws.canApply(fix) ? "" : "This code has changed. Build again to update the fix.")
                        }
                    }
                }
                if issue.id != issues.last?.id { Divider() }
            }
            if !actions.isEmpty {
                Divider()
                Text("Quick Fixes").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(Array(actions.prefix(8).enumerated()), id: \.offset) { _, action in
                    HStack {
                        Text(action["title"].string ?? "").font(.system(size: 11)).lineLimit(2)
                        Spacer()
                        Button("Apply") {
                            Task {
                                let resolved = await ws.lsp.resolveCodeAction(action)
                                guard document.version == actionsVersion else { ws.closePopover(); NSSound.beep(); return }
                                ws.applyWorkspaceEdit(resolved["edit"], service: ws.lsp)
                                ws.closePopover()
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 460)
        .task {
            guard let line = issues.first?.line else { return }
            let range = document.lineIndex.contentRange(ofLine: line, in: document.nsText)
            let version = document.version
            let all = await ws.lsp.codeActions(document, range: range)
            guard document.version == version else { return }
            actionsVersion = version
            actions = all.filter { ($0["kind"].string ?? "").hasPrefix("quickfix") || $0["isPreferred"].bool == true }
        }
    }
}

struct RenamePopoverView: View {
    let original: String
    let onCommit: (String) -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Rename “\(original)”").font(.system(size: 12, weight: .semibold))
            TextField("New name", text: $name)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
                .focused($focused)
                .onSubmit { if !name.isEmpty && name != original { onCommit(name) } }
            HStack {
                Spacer()
                Button("Rename") { onCommit(name) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.isEmpty || name == original)
            }
        }
        .padding(12)
        .frame(width: 300)
        .onAppear { name = original; focused = true }
    }
}

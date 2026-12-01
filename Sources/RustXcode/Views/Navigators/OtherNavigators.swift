import SwiftUI

// MARK: - Source Control (⌘2)

struct SourceControlNavigator: View {
    @Environment(Workspace.self) private var ws
    @State private var tab = 0
    @State private var filter = ""
    @State private var newBranch = ""
    @State private var showNewBranch = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Changes").tag(0)
                Text("Repositories").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            if !ws.git.isRepository {
                VStack(spacing: 10) {
                    EmptyStateView(title: "No Source Control", subtitle: "This project isn't in a Git repository.")
                    Button("Create Git Repository…") { Task { await ws.git.initRepository() } }
                    Spacer()
                }
            } else if tab == 0 {
                List {
                    Section {
                        ForEach(ws.git.changes.filter { filter.isEmpty || $0.url.lastPathComponent.localizedCaseInsensitiveContains(filter) }) { change in
                            HStack(spacing: 5) {
                                FileIcon(url: change.url)
                                Text(change.url.lastPathComponent).lineLimit(1)
                                Text(change.url.deletingLastPathComponent().relativePath(from: ws.rootURL))
                                    .foregroundStyle(.tertiary).font(.system(size: 11)).lineLimit(1)
                                Spacer()
                                Text(change.status.rawValue)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(change.status.color)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { if change.status != .deleted { ws.openFile(change.url) } }
                            .contextMenu {
                                Button("Show Changes") { ws.openComparison(change.url) }
                                Button("Discard Changes…") { ws.git.confirmDiscard([change.url]) }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([change.url]) }
                            }
                        }
                    } header: {
                        HStack {
                            Image(systemName: "arrow.triangle.branch")
                            Text(ws.git.branch ?? "—")
                            if ws.git.ahead > 0 { Text("↑\(ws.git.ahead)") }
                            if ws.git.behind > 0 { Text("↓\(ws.git.behind)") }
                            Spacer()
                            Button("Commit…") { ws.showCommitSheet = true }
                                .buttonStyle(.borderless)
                                .disabled(ws.git.changes.isEmpty)
                        }
                    }
                }
                .listStyle(.sidebar)
            } else {
                List {
                    Section("Branches") {
                        ForEach(ws.git.branches, id: \.self) { b in
                            HStack {
                                Image(systemName: "arrow.triangle.branch")
                                Text(b).fontWeight(b == ws.git.branch ? .semibold : .regular)
                                Spacer()
                                if b == ws.git.branch { Text("(current)").foregroundStyle(.secondary).font(.caption) }
                            }
                            .contextMenu {
                                Button("Checkout") { Task { await ws.git.checkout(b) } }.disabled(b == ws.git.branch)
                            }
                        }
                    }
                    if !ws.git.remoteBranches.isEmpty {
                        Section("Remotes") {
                            ForEach(ws.git.remoteBranches, id: \.self) { b in
                                Label(b, systemImage: "network")
                            }
                        }
                    }
                    if !ws.git.tags.isEmpty {
                        Section("Tags") {
                            ForEach(ws.git.tags, id: \.self) { t in Label(t, systemImage: "tag") }
                        }
                    }
                    Section("Recent Commits") {
                        ForEach(ws.git.recentCommits.prefix(25)) { c in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.message).lineLimit(2)
                                Text("\(c.author) · \(c.shortHash) · \(c.date.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
            NavigatorBottomBar(filter: $filter) {
                Menu {
                    Button("New Branch…") { showNewBranch = true }
                    Divider()
                    Button("Fetch Changes") { Task { await ws.git.fetch() } }
                    Button("Pull") { Task { await ws.git.pull() } }
                    Button("Push") { Task { await ws.git.push() } }
                    Divider()
                    Button("Refresh") { ws.git.refresh() }
                } label: { Label("Source Control Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                .iconHelp("Source Control Actions")
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .alert("New Branch", isPresented: $showNewBranch) {
            TextField("Branch name", text: $newBranch)
            Button("Create") { let n = newBranch; Task { await ws.git.createBranch(n) }; newBranch = "" }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - Symbols (⌘3)

struct SymbolNode: Identifiable, Hashable {
    var id: String
    var name: String
    var kind: OutlineSymbol.Kind?
    var url: URL?
    var range: NSRange?
    var children: [SymbolNode]?
}

struct SymbolNavigator: View {
    @Environment(Workspace.self) private var ws
    @State private var filter = ""

    private var tree: [SymbolNode] {
        _ = ws.symbolIndexVersion
        var types: [String: SymbolNode] = [:]
        var functions: [SymbolNode] = []
        var macros: [SymbolNode] = []
        var constants: [SymbolNode] = []
        var implMembers: [String: [SymbolNode]] = [:]
        func node(_ s: OutlineSymbol, _ url: URL) -> SymbolNode {
            SymbolNode(id: url.path + s.id, name: s.name, kind: s.kind, url: url, range: s.nameRange,
                       children: s.children.isEmpty ? nil : s.children.filter { $0.kind != .mark }.map { node($0, url) })
        }
        func visit(_ list: [OutlineSymbol], _ url: URL) {
            for s in list {
                switch s.kind {
                case .structType, .enumType, .traitType, .unionType, .typeAlias:
                    types[s.name] = node(s, url)
                case .function: if !s.isTest { functions.append(node(s, url)) }
                case .macro: macros.append(node(s, url))
                case .constant, .staticVar: constants.append(node(s, url))
                case .impl:
                    let target = s.name.components(separatedBy: " for ").last?.replacingOccurrences(of: "impl ", with: "")
                        .components(separatedBy: "<").first?.trimmingCharacters(in: .whitespaces) ?? s.name
                    implMembers[target, default: []] += s.children.map { node($0, url) }
                case .module: visit(s.children, url)
                default: break
                }
            }
        }
        for (url, symbols) in ws.symbolIndex.sorted(by: { $0.key.path < $1.key.path }) { visit(symbols, url) }
        for (name, members) in implMembers {
            guard var t = types[name] else { continue }
            t.children = (t.children ?? []) + members
            types[name] = t
        }
        func matches(_ n: SymbolNode) -> SymbolNode? {
            if filter.isEmpty { return n }
            let kids = (n.children ?? []).compactMap(matches)
            if n.name.localizedCaseInsensitiveContains(filter) { return n }
            if !kids.isEmpty { var c = n; c.children = kids; return c }
            return nil
        }
        var groups: [SymbolNode] = []
        let typeList = types.values.sorted { $0.name < $1.name }.compactMap(matches)
        if !typeList.isEmpty { groups.append(SymbolNode(id: "g.types", name: "Types", children: typeList)) }
        let fns = functions.sorted { $0.name < $1.name }.compactMap(matches)
        if !fns.isEmpty { groups.append(SymbolNode(id: "g.fns", name: "Functions", children: fns)) }
        let consts = constants.sorted { $0.name < $1.name }.compactMap(matches)
        if !consts.isEmpty { groups.append(SymbolNode(id: "g.consts", name: "Constants & Statics", children: consts)) }
        let macs = macros.sorted { $0.name < $1.name }.compactMap(matches)
        if !macs.isEmpty { groups.append(SymbolNode(id: "g.macros", name: "Macros", children: macs)) }
        return groups
    }

    var body: some View {
        VStack(spacing: 0) {
            let nodes = tree
            if nodes.isEmpty {
                EmptyStateView(title: "No Symbols", subtitle: filter.isEmpty ? "Symbols appear once Rust files are indexed." : "No matches")
            } else {
                List {
                    OutlineGroup(nodes, children: \.children) { n in
                        HStack(spacing: 5) {
                            if let k = n.kind { k.badge } else { Image(systemName: "folder").foregroundStyle(.secondary) }
                            Text(n.name).lineLimit(1)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if let url = n.url { ws.openFile(url, permanent: false, selecting: n.range) }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
            NavigatorBottomBar(filter: $filter)
        }
    }
}

// MARK: - Find (⌘4)

struct FindNavigator: View {
    @Environment(Workspace.self) private var ws
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var find = ws.find
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 2) {
                    Menu(find.mode.rawValue) { ForEach(FindModel.Mode.allCases) { m in Button(m.rawValue) { find.mode = m } } }
                        .menuStyle(.borderlessButton).fixedSize()
                    Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary)
                    Menu(find.style.rawValue) { ForEach(FindModel.Style.allCases) { s in Button(s.rawValue) { find.style = s } } }
                        .menuStyle(.borderlessButton).fixedSize()
                    if find.style == .text {
                        Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary)
                        Menu(find.matching.rawValue) { ForEach(FindModel.Matching.allCases) { m in Button(m.rawValue) { find.matching = m } } }
                            .menuStyle(.borderlessButton).fixedSize()
                    }
                    Spacer()
                }
                .font(.system(size: 11))
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Text", text: $find.query)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .onSubmit { find.search() }
                    Button(find.ignoreCase ? "Aa" : "Aa") { find.ignoreCase.toggle(); find.search() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: find.ignoreCase ? .regular : .bold))
                        .foregroundStyle(find.ignoreCase ? .secondary : Color.accentColor)
                        .iconHelp(find.ignoreCase ? "Ignoring Case" : "Matching Case")
                }
                .padding(5)
                .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.6)))
                if find.mode == .replace {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.2.squarepath").foregroundStyle(.secondary)
                        TextField("With", text: $find.replacement).textFieldStyle(.plain)
                    }
                    .padding(5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.6)))
                    HStack {
                        Spacer()
                        Button("Replace All") { find.replaceAll() }
                            .disabled(find.results.isEmpty)
                    }
                }
                HStack {
                    Text(find.summary).font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    if find.isSearching { ProgressView().controlSize(.mini) }
                }
            }
            .padding(8)
            Divider()
            List {
                ForEach(find.results) { file in
                    DisclosureGroup(isExpanded: .constant(true)) {
                        ForEach(file.matches) { m in
                            Text(highlighted(m))
                                .font(.system(size: 11))
                                .lineLimit(2)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    ws.openFile(m.url, permanent: false, selecting: m.range)
                                }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            FileIcon(url: file.url)
                            Text(file.url.lastPathComponent).fontWeight(.medium)
                            Text(file.url.deletingLastPathComponent().relativePath(from: ws.rootURL))
                                .foregroundStyle(.tertiary).font(.system(size: 10)).lineLimit(1)
                            Spacer()
                            CountBadge(count: file.matches.count)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
        .onAppear { focused = true }
        .onChange(of: ws.find.focusToken) { _, _ in focused = true }
    }

    private func highlighted(_ m: FindMatch) -> AttributedString {
        var a = AttributedString(m.lineText)
        let ns = m.lineText as NSString
        if m.rangeInLine.location >= 0, NSMaxRange(m.rangeInLine) <= ns.length,
           let r = Range(m.rangeInLine, in: m.lineText), let ar = Range(r, in: a) {
            a[ar].font = .system(size: 11, weight: .bold)
            a[ar].backgroundColor = Color.yellow.opacity(0.35)
        }
        return a
    }
}

// MARK: - Issues (⌘5)

struct IssueNavigator: View {
    @Environment(Workspace.self) private var ws
    @State private var filter = ""
    @State private var onlyErrors = false
    @State private var mode = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $mode) {
                Text("Buildtime").tag(0)
                Text("Live").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            let groups = ws.issues.groupedByFile.compactMap { group -> (URL?, [Issue])? in
                let list = group.issues.filter { issue in
                    (!onlyErrors || issue.severity == .error)
                    && (filter.isEmpty || issue.message.localizedCaseInsensitiveContains(filter))
                    && (mode == 0 ? issue.source != .live : issue.source == .live)
                }
                return list.isEmpty ? nil : (group.url, list)
            }
            if groups.isEmpty {
                EmptyStateView(title: "No Issues")
            } else {
                List {
                    ForEach(groups, id: \.0) { url, issues in
                        DisclosureGroup(isExpanded: .constant(true)) {
                            ForEach(issues) { issue in IssueRow(issue: issue) }
                        } label: {
                            HStack(spacing: 4) {
                                if let url { FileIcon(url: url); Text(url.lastPathComponent).fontWeight(.medium) }
                                else { Image(systemName: "shippingbox"); Text(ws.name).fontWeight(.medium) }
                                Spacer()
                                CountBadge(count: issues.count)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
            NavigatorBottomBar(filter: $filter) {
                Button { onlyErrors.toggle() } label: {
                    Image(systemName: "xmark.octagon").foregroundStyle(onlyErrors ? Color.xcodeError : .secondary)
                }
                .buttonStyle(.plain)
                .iconHelp("Show only errors")
            }
        }
    }
}

struct IssueRow: View {
    @Environment(Workspace.self) private var ws
    let issue: Issue
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: issue.severity.symbol)
                    .foregroundStyle(issue.severity.color)
                    .font(.system(size: 11))
                VStack(alignment: .leading, spacing: 1) {
                    Text(issue.message).font(.system(size: 12)).lineLimit(expanded ? nil : 3)
                    if !issue.locationDescription.isEmpty {
                        Text(issue.locationDescription + (issue.code.map { "  [\($0)]" } ?? ""))
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            }
            if expanded {
                ForEach(Array(issue.notes.enumerated()), id: \.offset) { _, note in
                    Text(note).font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 18)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { ws.jumpToIssue(issue) }
        .contextMenu {
            Button(expanded ? "Collapse" : "Show Notes") { expanded.toggle() }
            Button("Copy Message") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ANSIRenderer.stripped(issue.rendered ?? issue.message), forType: .string)
            }
            if let code = issue.code, code.hasPrefix("E") {
                Button("Explain \(code)") { NSWorkspace.shared.open(URL(string: "https://doc.rust-lang.org/error_codes/\(code).html")!) }
            }
            ForEach(issue.fixIts) { fix in
                Button("Fix: \(fix.title)") { ws.applyFixIt(fix) }.disabled(!ws.canApply(fix))
            }
        }
    }
}

// MARK: - Tests (⌘6)

struct TestTreeNode: Identifiable, Hashable {
    var id: String
    var name: String
    var test: TestItem?
    var tests: [TestItem]
    var children: [TestTreeNode]?
    var isFile = false
    var url: URL?
}

struct TestNavigator: View {
    @Environment(Workspace.self) private var ws
    @State private var filter = ""
    @State private var onlyFailing = false

    private var tree: [TestTreeNode] {
        let items = ws.tests.items.filter { t in
            (filter.isEmpty || t.path.localizedCaseInsensitiveContains(filter)) && (!onlyFailing || ws.tests.status(t) == .failed)
        }
        let byGroup = Dictionary(grouping: items, by: \.groupName)
        return byGroup.keys.sorted().map { group in
            let groupItems = byGroup[group] ?? []
            let byFile = Dictionary(grouping: groupItems, by: \.fileURL)
            let files = byFile.keys.sorted { $0.path < $1.path }.map { url -> TestTreeNode in
                let tests = byFile[url] ?? []
                return TestTreeNode(id: "f:\(url.path)", name: url.lastPathComponent, tests: tests,
                                    children: tests.map { TestTreeNode(id: $0.id, name: $0.path.components(separatedBy: "::").suffix(2).joined(separator: "::"), test: $0, tests: [$0]) },
                                    isFile: true, url: url)
            }
            return TestTreeNode(id: "g:\(group)", name: group, tests: groupItems, children: files)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(ws.tests.isRunning ? "Running tests…" : (ws.tests.lastRunSummary.isEmpty ? "\(ws.tests.items.count) tests" : ws.tests.lastRunSummary))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button { ws.build.test() } label: { Image(systemName: "play.fill") }
                    .buttonStyle(.borderless)
                    .iconHelp("Run all tests (⌘U)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            if ws.tests.items.isEmpty {
                EmptyStateView(title: "No Tests", subtitle: "Add #[test] functions to see them here.")
            } else {
                List {
                    HStack(spacing: 5) {
                        Image(systemName: "shippingbox.fill").foregroundStyle(Color.xcodeFolder)
                        Text(ws.activeScheme?.package ?? ws.name).fontWeight(.semibold)
                        Spacer()
                        TestStatusDiamond(status: aggregate(ws.tests.items)) { ws.build.test() }
                    }
                    OutlineGroup(tree, children: \.children) { node in
                        HStack(spacing: 5) {
                            if node.isFile { FileIcon(url: node.url!) }
                            else if node.test == nil { Image(systemName: "folder").foregroundStyle(.secondary) }
                            else { Image(systemName: "function").foregroundStyle(.secondary).font(.system(size: 10)) }
                            Text(node.name).lineLimit(1)
                            Spacer()
                            TestStatusDiamond(status: aggregate(node.tests)) {
                                ws.build.test(only: node.test.map { [$0] } ?? node.tests)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if let t = node.test {
                                ws.openFile(t.fileURL, selecting: NSRange(location: t.offset, length: t.name.utf16.count))
                            } else if let url = node.url { ws.openFile(url) }
                        }
                        .contextMenu {
                            Button("Run \"\(node.name)\"") { ws.build.test(only: node.test.map { [$0] } ?? node.tests) }
                        }
                        .help(node.test.flatMap { ws.tests.failureMessages[$0.id] } ?? "")
                    }
                }
                .listStyle(.sidebar)
            }
            NavigatorBottomBar(filter: $filter) {
                Button { onlyFailing.toggle() } label: {
                    Image(systemName: "xmark.diamond").foregroundStyle(onlyFailing ? Color.xcodeError : .secondary)
                }
                .buttonStyle(.plain)
                .iconHelp("Show only failing tests")
            }
        }
    }

    private func aggregate(_ items: [TestItem]) -> TestStatus {
        let statuses = items.map { ws.tests.status($0) }
        if statuses.contains(.running) { return .running }
        if statuses.contains(.failed) { return .failed }
        if !statuses.isEmpty, statuses.allSatisfy({ $0 == .passed || $0 == .skipped }) { return .passed }
        return .unknown
    }
}

struct TestStatusDiamond: View {
    let status: TestStatus
    let run: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: run) {
            ZStack {
                Image(systemName: hover ? "play.diamond.fill" : symbol)
                    .foregroundStyle(hover ? Color.accentColor : color)
                    .font(.system(size: 13))
                if status == .running && !hover { ProgressView().controlSize(.mini).scaleEffect(0.6) }
            }
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .iconHelp("Run")
    }

    private var symbol: String {
        switch status {
        case .passed: return "checkmark.diamond.fill"
        case .failed: return "xmark.diamond.fill"
        case .skipped: return "minus.diamond"
        case .running: return "diamond"
        case .unknown: return "diamond"
        }
    }
    private var color: Color {
        switch status {
        case .passed: return Color(nsColor: NSColor(hex: 0x34B35A))
        case .failed: return Color.xcodeError
        default: return .secondary
        }
    }
}

// MARK: - Debug (⌘7)

struct DebugNavigator: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        let dbg = ws.debugger
        VStack(spacing: 0) {
            if !dbg.isActive && !ws.build.isProgramRunning {
                EmptyStateView(title: "No Debug Session", subtitle: "Set a breakpoint and Run (⌘R) to debug with LLDB.")
            } else {
                if ws.monitor.isRunning {
                    DebugGaugesView()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    Divider()
                }
                List {
                    HStack(spacing: 6) {
                        Image(systemName: "shippingbox.fill").foregroundStyle(Color.xcodeFolder)
                        VStack(alignment: .leading) {
                            Text(ws.activeScheme?.displayName ?? ws.name).fontWeight(.semibold)
                            Text(verbatim: (dbg.processID.map(Int32.init) ?? ws.monitor.pid).map { "PID \($0)" } ?? (dbg.isActive ? "Launching…" : "Running"))
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(stateText).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    ForEach(dbg.threads) { thread in
                        DisclosureGroup(isExpanded: .constant(thread.id == dbg.stoppedThreadID || dbg.threads.count == 1)) {
                            ForEach(Array(thread.frames.enumerated()), id: \.element.id) { idx, frame in
                                HStack(spacing: 5) {
                                    Image(systemName: frame.isUserCode ? "person.fill" : "gearshape")
                                        .font(.system(size: 9))
                                        .foregroundStyle(frame.isUserCode ? Color.accentColor : .secondary)
                                    Text("\(idx) \(frame.name)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(frame.isUserCode ? .primary : .secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .padding(.vertical, 1)
                                .background(dbg.selectedFrame?.id == frame.id ? Color.accentColor.opacity(0.18) : .clear)
                                .contentShape(Rectangle())
                                .onTapGesture { Task { await dbg.select(frame) } }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "line.3.horizontal").font(.system(size: 9))
                                Text(verbatim: "Thread \(thread.id)").fontWeight(.medium)
                                Text(thread.name).foregroundStyle(.secondary).lineLimit(1)
                                if thread.id == dbg.stoppedThreadID {
                                    Text(dbg.stopDescription).font(.system(size: 10)).foregroundStyle(.green)
                                }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
    }

    private var stateText: String {
        switch ws.debugger.state {
        case .launching: return "Launching"
        case .running: return "Running"
        case .stopped: return "Paused"
        default: return ws.build.isProgramRunning ? "Running" : ""
        }
    }
}

// MARK: - Breakpoints (⌘8)

struct BreakpointNavigator: View {
    @Environment(Workspace.self) private var ws
    @State private var filter = ""

    var body: some View {
        VStack(spacing: 0) {
            let groups = Dictionary(grouping: ws.breakpoints.filter { filter.isEmpty || $0.fileURL.lastPathComponent.localizedCaseInsensitiveContains(filter) }, by: \.fileURL)
            if groups.isEmpty {
                EmptyStateView(title: "No Breakpoints", subtitle: "Click in the gutter to add a breakpoint.")
            } else {
                List {
                    HStack(spacing: 5) {
                        Image(systemName: "shippingbox.fill").foregroundStyle(Color.xcodeFolder)
                        Text(ws.name).fontWeight(.semibold)
                    }
                    ForEach(groups.keys.sorted { $0.path < $1.path }, id: \.self) { url in
                        DisclosureGroup(isExpanded: .constant(true)) {
                            ForEach(groups[url]!.sorted { $0.line < $1.line }) { bp in
                                BreakpointRow(breakpoint: bp)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                FileIcon(url: url)
                                Text(url.lastPathComponent)
                                Spacer()
                                CountBadge(count: groups[url]!.count)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
            NavigatorBottomBar(filter: $filter) {
                Button { ws.breakpointsActive.toggle() } label: {
                    Image(systemName: "arrowshape.right.fill")
                        .foregroundStyle(ws.breakpointsActive ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .iconHelp(ws.breakpointsActive ? "Deactivate breakpoints (⌘Y)" : "Activate breakpoints (⌘Y)")
            }
        }
    }
}

struct BreakpointRow: View {
    @Environment(Workspace.self) private var ws
    let breakpoint: Breakpoint
    @State private var editing = false

    private var functionName: String {
        let symbols = ws.documents[breakpoint.fileURL]?.symbols ?? ws.symbolIndex[breakpoint.fileURL] ?? []
        if let doc = ws.documents[breakpoint.fileURL] {
            let offset = doc.lineIndex.lineStart(breakpoint.line)
            if let s = symbols.innermost(containing: offset).last { return s.name + (s.kind == .function || s.kind == .method ? "()" : "") }
        }
        return breakpoint.fileURL.lastPathComponent
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                ws.setBreakpoint(url: breakpoint.fileURL, line: breakpoint.line, enabled: !breakpoint.isEnabled)
            } label: {
                Image(systemName: "arrowshape.right.fill")
                    .foregroundStyle(Color(nsColor: breakpoint.isEnabled && ws.breakpointsActive ? EditorTheme.breakpoint : EditorTheme.breakpointDisabled))
            }
            .buttonStyle(.plain)
            .iconHelp(breakpoint.isEnabled ? "Disable Breakpoint" : "Enable Breakpoint")
            Text(functionName).lineLimit(1)
            Text(verbatim: "line \(breakpoint.line + 1)").foregroundStyle(.secondary).font(.system(size: 11))
            if breakpoint.hasOptions {
                Image(systemName: breakpoint.isLogpoint ? "text.bubble" : "slider.horizontal.3")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
                    .help(breakpoint.condition.isEmpty ? "Has actions or options" : "Condition: \(breakpoint.condition)")
            }
            Spacer()
        }
        .popover(isPresented: $editing, arrowEdge: .trailing) {
            BreakpointEditorView(breakpointID: breakpoint.id).environment(ws)
        }
        .contentShape(Rectangle())
        .onTapGesture { ws.openFile(breakpoint.fileURL, permanent: true, line: breakpoint.line) }
        .contextMenu {
            Button(breakpoint.isEnabled ? "Disable Breakpoint" : "Enable Breakpoint") {
                ws.setBreakpoint(url: breakpoint.fileURL, line: breakpoint.line, enabled: !breakpoint.isEnabled)
            }
            Button("Edit Breakpoint…") { editing = true }
            Button("Delete Breakpoint") { ws.removeBreakpoint(url: breakpoint.fileURL, line: breakpoint.line) }
            Button("Reveal in Project Navigator") { ws.revealInNavigator(breakpoint.fileURL) }
        }
    }
}

// MARK: - Reports (⌘9)

struct ReportNavigator: View {
    @Environment(Workspace.self) private var ws
    @State private var filter = ""

    var body: some View {
        VStack(spacing: 0) {
            let reports = ws.build.reports.filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) }
            if reports.isEmpty {
                EmptyStateView(title: "No Reports", subtitle: "Build, run or test to create a report.")
            } else {
                List {
                    HStack(spacing: 5) {
                        Image(systemName: "shippingbox.fill").foregroundStyle(Color.xcodeFolder)
                        Text(ws.name).fontWeight(.semibold)
                    }
                    ForEach(reports) { report in
                        HStack(spacing: 6) {
                            Image(systemName: report.symbol).foregroundStyle(.secondary).frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(report.title).lineLimit(1)
                                Text(report.date.xcodeTimestamp).font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            reportStatusIcon(report)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { ws.openReport(report.id) }
                    }
                }
                .listStyle(.sidebar)
            }
            NavigatorBottomBar(filter: $filter)
        }
    }

    @ViewBuilder
    private func reportStatusIcon(_ r: BuildReport) -> some View {
        switch r.result {
        case .running: ProgressView().controlSize(.mini)
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(Color.xcodeError)
        case .cancelled: Image(systemName: "stop.circle").foregroundStyle(.secondary)
        }
    }
}

import SwiftUI

struct InspectorArea: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        @Bindable var ws = ws
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                ForEach(InspectorKind.allCases) { kind in
                    Button { ws.inspector = kind } label: {
                        Image(systemName: kind.symbol)
                            .symbolVariant(ws.inspector == kind ? .fill : .none)
                            .foregroundStyle(ws.inspector == kind ? Color.accentColor : .secondary)
                            .font(.system(size: 13))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .iconHelp("\(kind.title) Inspector (⌥⌘\(kind.rawValue + 1))")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch ws.inspector {
                    case .file: FileInspector()
                    case .history: HistoryInspector()
                    case .quickHelp: QuickHelpInspector()
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @State private var expanded = true

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() } } label: {
                HStack {
                    Text(title).font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 9)).rotationEffect(.degrees(expanded ? 0 : -90))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 6) { content }
                    .font(.system(size: 11))
            }
            Divider().padding(.top, 6)
        }
        .padding(.bottom, 8)
    }
}

struct InspectorRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content
    init(_ label: String, @ViewBuilder content: () -> Content) { self.label = label; self.content = content() }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 72, alignment: .trailing)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct FileInspector: View {
    @Environment(Workspace.self) private var ws
    @Bindable private var settings = AppSettings.shared
    @State private var name = ""

    private var url: URL? {
        if let doc = ws.activeDocument { return doc.url }
        if let sel = ws.navigatorSelection { return sel }
        return nil
    }

    var body: some View {
        if let url {
            let doc = ws.documents[url]
            InspectorSection("Identity and Type") {
                InspectorRow("Name") {
                    TextField("", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { if name != url.lastPathComponent { ws.renameItem(url, to: name) } }
                }
                InspectorRow("Type") { Text(url.isDirectoryURL ? "Folder" : SourceLanguage(url: url).displayName) }
                InspectorRow("Location") { Text("Relative to Project") }
                InspectorRow("") { Text(url.relativePath(from: ws.rootURL)).foregroundStyle(.secondary).lineLimit(2) }
                InspectorRow("Full Path") {
                    HStack(alignment: .top) {
                        Text(url.path).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(4)
                        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "arrow.right.circle.fill") }
                            .buttonStyle(.plain).iconHelp("Show in Finder")
                    }
                }
            }
            .onAppear { name = url.lastPathComponent }
            .onChange(of: url) { _, new in name = new.lastPathComponent }

            if let doc {
                InspectorSection("Text Settings") {
                    InspectorRow("Encoding") { Text("Unicode (UTF-8)") }
                    InspectorRow("Line Endings") { Text(doc.lineEnding == "\r\n" ? "Windows (CRLF)" : "macOS / Unix (LF)") }
                    InspectorRow("Indent Using") {
                        Picker("", selection: $settings.useSpaces) {
                            Text("Spaces").tag(true)
                            Text("Tabs").tag(false)
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }
                    InspectorRow("Widths") {
                        HStack {
                            Stepper("Tab \(settings.tabWidth)", value: $settings.tabWidth, in: 1...16).controlSize(.small)
                            Stepper("Indent \(settings.indentWidth)", value: $settings.indentWidth, in: 1...16).controlSize(.small)
                        }
                    }
                    InspectorRow("") { Toggle("Wrap lines", isOn: $settings.wrapLines).controlSize(.small) }
                }
                InspectorSection("Document") {
                    InspectorRow("Lines") { Text("\(doc.lineCount)") }
                    InspectorRow("Characters") { Text("\(doc.characterCount)") }
                    InspectorRow("Cursor") { Text("Line \(doc.cursorLine + 1), Column \(doc.cursorColumn + 1)" + (doc.selectionLength > 0 ? " (\(doc.selectionLength) selected)" : "")) }
                    InspectorRow("Status") { Text(doc.isDirty ? "Modified" : "Saved") }
                }
            }
            if ws.git.isRepository {
                InspectorSection("Source Control") {
                    InspectorRow("Repository") { Text(ws.rootURL.lastPathComponent) }
                    InspectorRow("Branch") { Text(ws.git.branch ?? "—") }
                    InspectorRow("Status") { Text(ws.git.statuses[url].map { statusName($0) } ?? "Unmodified") }
                }
            }
            if url.lastPathComponent == "Cargo.toml" || ws.activeTab?.content == .project, let pkg = ws.metadata?.members.first {
                InspectorSection("Package") {
                    InspectorRow("Name") { Text(pkg.name) }
                    InspectorRow("Version") { Text(pkg.version) }
                    InspectorRow("Edition") { Text(pkg.edition ?? "2015") }
                    InspectorRow("Targets") { Text("\(pkg.targets.count)") }
                    InspectorRow("Deps") { Text("\(pkg.dependencies.count)") }
                }
            }
        } else {
            Text("No Selection").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 40)
        }
    }

    private func statusName(_ s: GitFileStatus) -> String {
        switch s {
        case .modified: return "Modified"
        case .added: return "Added"
        case .deleted: return "Deleted"
        case .untracked: return "Untracked"
        case .renamed: return "Renamed"
        case .conflicted: return "Conflicted"
        case .typeChanged: return "Type Changed"
        }
    }
}

struct HistoryInspector: View {
    @Environment(Workspace.self) private var ws
    @State private var commits: [GitCommit] = []
    @State private var loadedFor: URL?

    var body: some View {
        let url = ws.activeDocument?.url
        VStack(alignment: .leading, spacing: 10) {
            if !ws.git.isRepository {
                Text("Not under source control").foregroundStyle(.secondary)
            } else if commits.isEmpty {
                Text(url == nil ? "No file selected" : "No history").foregroundStyle(.secondary)
            }
            ForEach(commits) { c in
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.message).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text(c.author)
                        Spacer()
                        Text(c.shortHash).font(.system(size: 10, design: .monospaced))
                    }
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    Text(c.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 10)).foregroundStyle(.tertiary)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.4)))
            }
        }
        .task(id: url) {
            guard let url, url != loadedFor else { return }
            loadedFor = url
            commits = await ws.git.log(arguments: ["-n", "30"], path: url)
        }
    }
}

struct QuickHelpInspector: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        if let qh = ws.quickHelp {
            VStack(alignment: .leading, spacing: 8) {
                Text("Quick Help").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Text(qh.symbol).font(.system(size: 14, weight: .semibold))
                Divider()
                MarkdownView(markdown: qh.markdown, codeFontSize: 11)
            }
        } else {
            VStack(spacing: 6) {
                Text("No Quick Help").foregroundStyle(.secondary)
                Text("Move the cursor onto a symbol, or ⌥-click it in the editor.").font(.system(size: 11)).foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
        }
    }
}

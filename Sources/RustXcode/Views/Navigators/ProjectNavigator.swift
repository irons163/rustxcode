import SwiftUI

struct ProjectNavigator: View {
    @Environment(Workspace.self) private var ws
    @State private var showOnlyChanged = false
    @State private var renaming: URL?
    @State private var newName = ""
    @State private var deleting: [URL] = []
    @State private var showDeleteConfirm = false

    private var displayedTree: FileNode? {
        guard var tree = ws.fileTree else { return nil }
        if showOnlyChanged {
            tree = tree.filtered(keeping: Set(ws.git.statuses.keys)) ?? FileNode(url: tree.url, name: tree.name, isDirectory: true, children: [])
        }
        if !ws.navigatorFilter.isEmpty {
            tree = tree.filtered(ws.navigatorFilter) ?? FileNode(url: tree.url, name: tree.name, isDirectory: true, children: [])
        }
        return tree
    }

    var body: some View {
        @Bindable var ws = ws
        VStack(spacing: 0) {
            if let tree = displayedTree {
                List(selection: $ws.navigatorSelection) {
                    ProjectRootRow(tree: tree, forceExpand: !ws.navigatorFilter.isEmpty || showOnlyChanged)
                }
                .listStyle(.sidebar)
                .environment(\.defaultMinListRowHeight, 22)
                .contextMenu(forSelectionType: URL.self) { urls in
                    contextMenu(for: urls)
                } primaryAction: { urls in
                    for url in urls {
                        if url == ws.rootURL { ws.openProjectEditor() }
                        else if url.isDirectoryURL { ws.expandedFolders.formSymmetricDifference([url]) }
                        else { ws.openFile(url, permanent: true, focus: true) }
                    }
                }
                .onChange(of: ws.navigatorSelection) { _, newValue in
                    guard let url = newValue else { return }
                    if url == ws.rootURL { ws.openProjectEditor(); return }
                    if !url.isDirectoryURL { ws.openFile(url, permanent: false) }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            NavigatorBottomBar(filter: $ws.navigatorFilter) {
                Menu {
                    Button("New File…") { ws.newFileFolder = selectedFolder; ws.showNewFileSheet = true }
                    Button("New Group") { ws.createFolder(in: selectedFolder) }
                    Divider()
                    Button("Add Files to “\(ws.name)”…") { addFiles() }
                } label: {
                    Label("Add File or Group", systemImage: "plus").labelStyle(.iconOnly)
                }
                .iconHelp("Add File or Group")
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            } trailing: {
                Button { showOnlyChanged.toggle() } label: {
                    Image(systemName: "plusminus.circle")
                        .foregroundStyle(showOnlyChanged ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .iconHelp("Show only files with source-control status")
            }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let url = renaming { ws.renameItem(url, to: newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("Enter a new name for “\(renaming?.lastPathComponent ?? "")”.")
        }
        .confirmationDialog("Move \(deleting.count == 1 ? "“\(deleting[0].lastPathComponent)”" : "\(deleting.count) items") to the Trash?",
                            isPresented: $showDeleteConfirm) {
            Button("Move to Trash", role: .destructive) { ws.moveToTrash(deleting) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var selectedFolder: URL {
        guard let sel = ws.navigatorSelection else { return ws.rootURL.appendingPathComponent("src").isDirectoryURL ? ws.rootURL.appendingPathComponent("src") : ws.rootURL }
        return sel.isDirectoryURL ? sel : sel.deletingLastPathComponent()
    }

    @ViewBuilder
    private func contextMenu(for urls: Set<URL>) -> some View {
        if let url = urls.first {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
            if !url.isDirectoryURL {
                Button("Open in New Tab") { ws.openFile(url, permanent: true) }
                Button("Open in New Editor on Right") {
                    ws.addEditor(axis: .horizontal)
                    ws.openFile(url, permanent: true, focus: true)
                }
                Button("Open with External Editor") { NSWorkspace.shared.open(url) }
            }
            Divider()
            Button("New File…") { ws.newFileFolder = url.isDirectoryURL ? url : url.deletingLastPathComponent(); ws.showNewFileSheet = true }
            Button("New Group") { ws.createFolder(in: url.isDirectoryURL ? url : url.deletingLastPathComponent()) }
            Divider()
            if url != ws.rootURL {
                Button("Rename…") { newName = url.lastPathComponent; renaming = url }
                Button("Delete") { deleting = Array(urls); showDeleteConfirm = true }
            }
            if ws.git.isRepository, urls.contains(where: { ws.git.statuses[$0] != nil }) {
                Divider()
                Menu("Source Control") {
                    Button("Show Changes") { ws.openComparison(url) }
                    Button("Commit Selected Files…") { ws.showCommitSheet = true }
                    Button("Discard Changes in Selected Files…") {
                        ws.git.confirmDiscard(Array(urls))
                    }
                }
            }
            Divider()
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
            }
        }
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        for src in panel.urls {
            let dst = selectedFolder.appendingPathComponent(src.lastPathComponent)
            do { try FileManager.default.copyItem(at: src, to: dst) } catch { ws.presentError(error); break }
        }
        ws.reloadTree()
    }
}

struct ProjectRootRow: View {
    @Environment(Workspace.self) private var ws
    let tree: FileNode
    let forceExpand: Bool

    var body: some View {
        DisclosureGroup(isExpanded: expansion(tree.url)) {
            ForEach(tree.children ?? []) { node in
                FileTreeRow(node: node, forceExpand: forceExpand)
            }
        } label: {
            HStack(spacing: 5) {
                FileIcon(url: tree.url, isDirectory: true, isRoot: true, size: 15)
                Text(ws.name).fontWeight(.semibold).lineLimit(1)
                Spacer()
            }
        }
        .tag(tree.url)
    }

    private func expansion(_ url: URL) -> Binding<Bool> {
        Binding(get: { forceExpand || ws.expandedFolders.contains(url) },
                set: { v in if v { ws.expandedFolders.insert(url) } else { ws.expandedFolders.remove(url) } })
    }
}

struct FileTreeRow: View {
    @Environment(Workspace.self) private var ws
    let node: FileNode
    let forceExpand: Bool

    var body: some View {
        if node.isDirectory {
            DisclosureGroup(isExpanded: Binding(get: { forceExpand || ws.expandedFolders.contains(node.url) },
                                                set: { v in if v { ws.expandedFolders.insert(node.url) } else { ws.expandedFolders.remove(node.url) } })) {
                ForEach(node.children ?? []) { child in
                    FileTreeRow(node: child, forceExpand: forceExpand)
                }
            } label: {
                FileRowLabel(node: node)
            }
            .tag(node.url)
        } else {
            FileRowLabel(node: node)
                .tag(node.url)
        }
    }
}

struct FileRowLabel: View {
    @Environment(Workspace.self) private var ws
    let node: FileNode

    var body: some View {
        HStack(spacing: 5) {
            FileIcon(url: node.url, isDirectory: node.isDirectory)
            Text(node.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(node.name == "target" ? .secondary : .primary)
            Spacer(minLength: 4)
            if ws.documents[node.url]?.isDirty == true {
                Circle().fill(.secondary).frame(width: 5, height: 5).help("Unsaved changes")
            }
            if let status = ws.git.statuses[node.url] {
                Text(status.rawValue)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(status.color)
                    .help(statusHelp(status))
            }
        }
    }

    private func statusHelp(_ s: GitFileStatus) -> String {
        switch s {
        case .modified: return "Modified"
        case .added: return "Added"
        case .deleted: return "Deleted"
        case .untracked: return "Untracked"
        case .renamed: return "Renamed"
        case .conflicted: return "Conflicted"
        case .typeChanged: return "Type changed"
        }
    }
}

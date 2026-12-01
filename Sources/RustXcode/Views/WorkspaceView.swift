import SwiftUI
import AppKit

struct WorkspaceView: View {
    @Bindable var workspace: Workspace

    var body: some View {
        NavigationSplitView(columnVisibility: $workspace.columnVisibility) {
            NavigatorArea()
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 520)
        } detail: {
            EditorAndDebugArea()
        }
        .inspector(isPresented: $workspace.showInspector) {
            InspectorArea()
                .inspectorColumnWidth(min: 240, ideal: 290, max: 460)
        }
        .toolbar { WorkspaceToolbar(workspace: workspace) }
        .navigationTitle(workspace.name)
        .navigationSubtitle(workspace.git.branch ?? "")
        .environment(workspace)
        .focusedSceneValue(\.workspace, workspace)
        .background(WindowAccessor { window in
            workspace.guardClosing(of: window)
            guard workspace.window !== window else { return }
            workspace.window = window
            window.tabbingMode = .preferred
            window.setFrameAutosaveName("Workspace-\(workspace.rootURL.path)")
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { WorkspaceRegistry.shared.close(workspace) }
            }
        })
        .sheet(isPresented: $workspace.showSchemeEditor) { SchemeEditorView().environment(workspace) }
        .sheet(isPresented: $workspace.showNewFileSheet) { NewFileView().environment(workspace) }
        .sheet(isPresented: $workspace.showCommitSheet) { CommitView().environment(workspace) }
        .sheet(isPresented: $workspace.showLibrary) { LibraryView().environment(workspace) }
        .overlay(alignment: .top) {
            if workspace.showOpenQuickly {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.001)
                        .onTapGesture { workspace.showOpenQuickly = false }
                    OpenQuicklyView()
                        .environment(workspace)
                        .padding(.top, 60)
                }
            }
        }
    }
}

struct WorkspaceToolbar: ToolbarContent {
    @Bindable var workspace: Workspace

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { workspace.build.run() } label: {
                Label("Run", systemImage: "play.fill")
            }
            .help("Build and then run the current scheme (⌘R)")
            .disabled(workspace.activeScheme?.isRunnable != true)

            Button { workspace.build.stop() } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .help("Stop the running scheme or action (⌘.)")
            .disabled(!workspace.build.isBusy)
        }
        ToolbarItem(placement: .principal) {
            HStack(spacing: 6) {
                SchemeChooser()
                ActivityView()
            }
            .environment(workspace)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { workspace.showLibrary = true } label: {
                Label("Library", systemImage: "plus")
            }
            .help("Show the Snippets library (⇧⌘L)")
            Button { workspace.toggleInspector() } label: {
                Label("Inspectors", systemImage: "sidebar.trailing")
            }
            .help("Show or hide the Inspectors (⌥⌘0)")
        }
    }
}

/// "hello_rust › My Mac" scheme and destination chooser.
struct SchemeChooser: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        HStack(spacing: 2) {
            Menu {
                ForEach(ws.schemes) { scheme in
                    Button {
                        ws.activeSchemeID = scheme.id
                    } label: {
                        if scheme.id == ws.activeSchemeID { Label(scheme.displayName, systemImage: "checkmark") } else { Text(scheme.displayName) }
                    }
                }
                if !ws.schemes.isEmpty { Divider() }
                Button("Edit Scheme…") { ws.showSchemeEditor = true }
                Button("Reload Cargo Metadata") { ws.loadMetadata() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "shippingbox")
                        .foregroundStyle(Color.xcodeRust)
                    Text(ws.activeScheme?.displayName ?? (ws.hasCargoManifest ? "Loading…" : "No Scheme"))
                        .lineLimit(1)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)

            Menu {
                ForEach(ws.destinations) { d in
                    Button {
                        ws.destination = d
                    } label: {
                        if d == ws.destination { Label(d.name, systemImage: "checkmark") } else { Text(d.name) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: ws.destination.isHost ? "macbook" : "cpu")
                    Text(ws.destination.name).lineLimit(1)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
    }
}

/// Xcode's activity view: project | status | issue counts, with a progress bar.
struct ActivityView: View {
    @Environment(Workspace.self) private var ws

    private var statusText: (String, String?) {
        let a = ws.build.activity
        if a.isBusy { return (a.detail, nil) }
        if let p = ws.lsp.activeProgress, ws.lsp.state != .ready || !ws.lsp.quiescent {
            let title = p.title.isEmpty ? "Indexing" : p.title
            let message = p.message.flatMap { $0.isEmpty ? nil : $0 }
            return (title, message)
        }
        if let date = a.date { return (a.detail, date.xcodeTimestamp) }
        switch ws.lsp.state {
        case .starting: return ("Starting rust-analyzer…", nil)
        case .indexing: return ("Indexing…", nil)
        case .unavailable(let why): return (ws.hasCargoManifest ? "Ready" : "Not a Cargo package", why)
        default: return ("Ready", nil)
        }
    }

    private var progress: Double? {
        if ws.build.activity.isBusy { return ws.build.activity.progress }
        if let p = ws.lsp.activeProgress?.percentage, ws.lsp.state != .ready || !ws.lsp.quiescent { return Double(p) / 100 }
        return nil
    }

    var body: some View {
        let (primary, secondary) = statusText
        HStack(spacing: 6) {
            Text(ws.name)
                .fontWeight(.medium)
                .lineLimit(1)
            Text("|").foregroundStyle(.tertiary)
            Text(primary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let secondary {
                Text("|").foregroundStyle(.tertiary)
                Text(secondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if ws.build.activity.isBusy {
                ProgressView().controlSize(.mini)
            }
            if ws.issues.errorCount > 0 {
                Button { ws.showNavigator(.issue) } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "xmark.octagon.fill").foregroundStyle(Color.xcodeError)
                        Text("\(ws.issues.errorCount)")
                    }
                }
                .buttonStyle(.plain)
                .iconHelp("\(ws.issues.errorCount) error\(ws.issues.errorCount == 1 ? "" : "s")")
            }
            if ws.issues.warningCount > 0 {
                Button { ws.showNavigator(.issue) } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.xcodeWarning)
                        Text("\(ws.issues.warningCount)")
                    }
                }
                .buttonStyle(.plain)
                .iconHelp("\(ws.issues.warningCount) warning\(ws.issues.warningCount == 1 ? "" : "s")")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(minWidth: 300, idealWidth: 460, maxWidth: 620, minHeight: 22)
        .overlay(alignment: .bottom) {
            if let progress {
                GeometryReader { geo in
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(4, geo.size.width * progress), height: 2)
                        .animation(.easeOut(duration: 0.2), value: progress)
                }
                .frame(height: 2)
                .padding(.horizontal, 6)
            }
        }
    }
}

/// Editor with the resizable debug area beneath it.
struct EditorAndDebugArea: View {
    @Environment(Workspace.self) private var ws
    @State private var dragStart: CGFloat?

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                EditorArea()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if ws.showDebugArea {
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(height: 1)
                        .overlay(
                            Color.clear
                                .frame(height: 8)
                                .contentShape(Rectangle())
                                .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                                .gesture(DragGesture(minimumDistance: 1)
                                    .onChanged { value in
                                        if dragStart == nil { dragStart = ws.debugAreaHeight }
                                        let h = (dragStart ?? 230) - value.translation.height
                                        ws.debugAreaHeight = min(max(90, h), geo.size.height - 120)
                                    }
                                    .onEnded { _ in dragStart = nil })
                        )
                    DebugAreaView()
                        .frame(maxWidth: .infinity)
                        .frame(height: ws.debugAreaHeight)
                        .transition(.move(edge: .bottom))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

import SwiftUI
import AppKit

@main
struct RustXcodeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Used by Scripts/build-app.sh to produce the .icns from the SwiftUI icon.
        if let idx = CommandLine.arguments.firstIndex(of: "--render-icon"), idx + 1 < CommandLine.arguments.count {
            IconRenderer.render(to: CommandLine.arguments[idx + 1])
            exit(0)
        }
    }

    var body: some Scene {
        Window("Welcome to RustXcode", id: WindowID.welcome) {
            WelcomeView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .commands {
            AppCommands()
            WindowCommands()
        }

        WindowGroup("Workspace", id: WindowID.workspace, for: URL.self) { $url in
            WorkspaceWindow(url: url)
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1440, height: 900)

        Window("New Project", id: WindowID.newProject) {
            NewProjectView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)
        .commandsRemoved()

        // Window › Organizer (with its key binding) comes from WindowCommands.
        Window("Organizer", id: WindowID.organizer) {
            OrganizerView()
        }
        .defaultSize(width: 900, height: 520)
        .commandsRemoved()

        Settings {
            SettingsView()
        }
    }
}

enum WindowID {
    static let welcome = "welcome"
    static let workspace = "workspace"
    static let newProject = "new-project"
    static let organizer = "organizer"
}

/// Bridges SwiftUI's openWindow to AppKit entry points (Finder open, NSOpenPanel).
@MainActor
final class WindowRouter {
    static let shared = WindowRouter()
    var openWindow: OpenWindowAction?
    var dismissWindow: DismissWindowAction?
    private var pendingURLs: [URL] = []

    func register(open: OpenWindowAction, dismiss: DismissWindowAction) {
        openWindow = open
        dismissWindow = dismiss
        let urls = pendingURLs
        pendingURLs = []
        urls.forEach(openProject)
    }

    func registerFromCommands(open: OpenWindowAction, dismiss: DismissWindowAction) {
        guard openWindow == nil else { return }
        DispatchQueue.main.async { self.register(open: open, dismiss: dismiss) }
    }

    func openProject(_ url: URL) {
        var target = url.canonical
        if !target.isDirectoryURL {
            // Opening Cargo.toml or any file opens its containing package.
            var dir = target.deletingLastPathComponent()
            var probe = dir
            while probe.path != "/" {
                if FileManager.default.fileExists(atPath: probe.appendingPathComponent("Cargo.toml").path) { dir = probe; break }
                probe = probe.deletingLastPathComponent()
            }
            let file = target
            target = dir
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                WorkspaceRegistry.shared.workspace(for: dir).openFile(file, permanent: true)
            }
        }
        guard let openWindow else { pendingURLs.append(target); return }
        RecentProjects.shared.add(target)
        openWindow(id: WindowID.workspace, value: target)
        dismissWindow?(id: WindowID.welcome)
    }

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a Cargo package folder or Cargo.toml"
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url {
            openProject(url)
        }
    }

    func showWelcome() {
        openWindow?(id: WindowID.welcome)
    }
}

@MainActor
@Observable
final class RecentProjects {
    static let shared = RecentProjects()
    private(set) var urls: [URL] = []

    private init() {
        let paths = UserDefaults.standard.stringArray(forKey: "recentProjects") ?? []
        urls = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func add(_ url: URL) {
        let u = url.canonical
        urls.removeAll { $0.canonical == u }
        urls.insert(u, at: 0)
        if urls.count > 12 { urls.removeLast(urls.count - 12) }
        save()
        NSDocumentController.shared.noteNewRecentDocumentURL(u)
    }

    func remove(_ url: URL) {
        urls.removeAll { $0 == url }
        save()
    }

    func clear() {
        urls = []
        save()
    }

    private func save() {
        UserDefaults.standard.set(urls.map(\.path), forKey: "recentProjects")
    }
}

struct WorkspaceFocusedKey: FocusedValueKey { typealias Value = Workspace }

extension FocusedValues {
    var workspace: Workspace? {
        get { self[WorkspaceFocusedKey.self] }
        set { self[WorkspaceFocusedKey.self] = newValue }
    }
}

/// Root of a workspace window.
struct WorkspaceWindow: View {
    let url: URL?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let url {
                WorkspaceView(workspace: WorkspaceRegistry.shared.workspace(for: url))
            } else {
                Color.clear
                    .frame(width: 10, height: 10)
                    .onAppear {
                        openWindow(id: WindowID.welcome)
                        dismiss()
                    }
            }
        }
        .onAppear { WindowRouter.shared.register(open: openWindow, dismiss: dismissWindow) }
    }
}


@MainActor
enum IconRenderer {
    static func render(to directory: String) {
        let sizes = [16, 32, 64, 128, 256, 512, 1024]
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for size in sizes {
            let inset = CGFloat(size) * 0.1
            let view = AppIconView(size: CGFloat(size) - inset * 2)
                .padding(inset)
                .frame(width: CGFloat(size), height: CGFloat(size))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            guard let cg = renderer.cgImage else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            guard let data = rep.representation(using: .png, properties: [:]) else { continue }
            let names: [String]
            switch size {
            case 16: names = ["icon_16x16.png"]
            case 32: names = ["icon_16x16@2x.png", "icon_32x32.png"]
            case 64: names = ["icon_32x32@2x.png"]
            case 128: names = ["icon_128x128.png"]
            case 256: names = ["icon_128x128@2x.png", "icon_256x256.png"]
            case 512: names = ["icon_256x256@2x.png", "icon_512x512.png"]
            default: names = ["icon_512x512@2x.png"]
            }
            for n in names { try? data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(n)) }
        }
    }
}

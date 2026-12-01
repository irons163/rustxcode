import SwiftUI

/// App icon drawn in code (an original design: a rust-orange gear around a hammer).
struct AppIconView: View {
    var size: CGFloat = 128

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: 0x2B2F3A)), Color(nsColor: NSColor(hex: 0x14161C))],
                                     startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: size * 0.01)
            Image(systemName: "gearshape.fill")
                .font(.system(size: size * 0.62, weight: .regular))
                .foregroundStyle(LinearGradient(colors: [Color(nsColor: NSColor(hex: 0xF0814A)), Color(nsColor: NSColor(hex: 0xB7410E))],
                                                startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle()
                .fill(Color(nsColor: NSColor(hex: 0x1B1E26)))
                .frame(width: size * 0.3, height: size * 0.3)
            Image(systemName: "hammer.fill")
                .font(.system(size: size * 0.2, weight: .bold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(-20))
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.3), radius: size * 0.04, y: size * 0.02)
    }
}

struct WelcomeView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Bindable private var settings = AppSettings.shared
    @State private var recents = RecentProjects.shared
    @State private var selectedRecent: URL?
    @State private var showClone = false
    @State private var cloneURL = ""
    @State private var cloning = false
    @State private var cloneError: String?

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Spacer(minLength: 30)
                AppIconView(size: 128)
                Text("RustXcode")
                    .font(.system(size: 34, weight: .semibold))
                    .padding(.top, 16)
                Text("Version \(version)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 8) {
                    WelcomeButton(icon: "plus.square", title: "Create New Project…") {
                        openWindow(id: WindowID.newProject)
                    }
                    WelcomeButton(icon: "square.and.arrow.down.on.square", title: "Clone Git Repository…") {
                        showClone = true
                    }
                    WelcomeButton(icon: "folder", title: "Open Existing Project…") {
                        WindowRouter.shared.showOpenPanel()
                    }
                }
                .padding(.top, 34)
                Spacer()
                Toggle("Show this window when RustXcode launches", isOn: $settings.showWelcomeAtLaunch)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 18)
            }
            .frame(width: 500)

            VStack(spacing: 0) {
                if recents.urls.isEmpty {
                    Text("No Recent Projects")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selectedRecent) {
                        ForEach(recents.urls, id: \.self) { url in
                            HStack(spacing: 10) {
                                Image(systemName: "shippingbox.fill")
                                    .font(.system(size: 22))
                                    .foregroundStyle(Color.xcodeFolder)
                                    .frame(width: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(url.lastPathComponent).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                    Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                            }
                            .padding(.vertical, 4)
                            .tag(url)
                        }
                    }
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                    .contextMenu(forSelectionType: URL.self) { urls in
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
                        Button("Remove from Recents") { urls.forEach { recents.remove($0) } }
                    } primaryAction: { urls in
                        if let u = urls.first { open(u) }
                    }
                }
            }
            .frame(width: 320)
            .background(.thinMaterial)
        }
        .frame(width: 820, height: 480)
        .ignoresSafeArea()
        .onAppear { WindowRouter.shared.register(open: openWindow, dismiss: dismissWindow) }
        .sheet(isPresented: $showClone) { cloneSheet }
    }

    private func open(_ url: URL) {
        WindowRouter.shared.openProject(url)
    }

    private var cloneSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Clone a Git Repository").font(.headline)
            TextField("Repository URL", text: $cloneURL, prompt: Text("https://github.com/owner/repo.git"))
                .textFieldStyle(.roundedBorder)
                .frame(width: 420)
            if let cloneError { Text(cloneError).font(.caption).foregroundStyle(Color.xcodeError).lineLimit(4) }
            HStack {
                if cloning { ProgressView().controlSize(.small); Text("Cloning…").foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { showClone = false }.keyboardShortcut(.cancelAction)
                Button("Clone") { clone() }.keyboardShortcut(.defaultAction).disabled(cloneURL.isEmpty || cloning)
            }
        }
        .padding(20)
    }

    private func clone() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Clone"
        panel.message = "Choose where to clone the repository"
        guard panel.runModal() == .OK, let dir = panel.url, let git = ShellEnvironment.which("git") else { return }
        let name = URL(string: cloneURL)?.deletingPathExtension().lastPathComponent ?? "repository"
        let dest = dir.appendingPathComponent(name)
        cloning = true
        cloneError = nil
        Task {
            let r = await ProcessRunner.capture(git, ["clone", cloneURL, dest.path], in: dir, timeout: 600)
            cloning = false
            if r.status == 0 {
                showClone = false
                open(dest)
            } else {
                cloneError = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }
}

struct WelcomeButton: View {
    let icon: String
    let title: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17))
                    .frame(width: 30, height: 30)
                    .foregroundStyle(.secondary)
                Text(title).font(.system(size: 13, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(width: 330)
            .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Color.primary.opacity(0.08) : Color.primary.opacity(0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - New Project

struct ProjectTemplate: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var icon: String
    var detail: String
    var kind: Kind
    enum Kind { case binary, library, workspace, procMacro, wasm }
}

struct NewProjectView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var category = 0
    @State private var template: ProjectTemplate?
    @State private var name = ""
    @State private var edition = "2024"
    @State private var createGit = true
    @State private var errorMessage: String?
    @State private var creating = false

    private let categories = ["Application", "Library", "Workspace"]
    private var templates: [ProjectTemplate] {
        switch category {
        case 0: return [
            ProjectTemplate(name: "Command Line Tool", icon: "terminal.fill", detail: "A binary crate with a main function (cargo new --bin).", kind: .binary),
        ]
        case 1: return [
            ProjectTemplate(name: "Library", icon: "building.columns.fill", detail: "A library crate with unit tests (cargo new --lib).", kind: .library),
            ProjectTemplate(name: "Procedural Macro", icon: "wand.and.stars", detail: "A proc-macro library crate.", kind: .procMacro),
            ProjectTemplate(name: "WebAssembly Library", icon: "globe", detail: "A cdylib crate suitable for wasm32 targets.", kind: .wasm),
        ]
        default: return [
            ProjectTemplate(name: "Cargo Workspace", icon: "square.stack.3d.up.fill", detail: "A virtual workspace with one member binary crate.", kind: .workspace),
        ]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(step == 0 ? "Choose a template for your new project:" : "Choose options for your new project:")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 12)
            if step == 0 {
                Picker("", selection: $category) {
                    ForEach(categories.indices, id: \.self) { Text(categories[$0]).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 360)
                .padding(.horizontal, 20)
                Divider().padding(.top, 12)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(140), spacing: 16), count: 4), alignment: .leading, spacing: 16) {
                        ForEach(templates) { t in
                            VStack(spacing: 8) {
                                Image(systemName: t.icon)
                                    .font(.system(size: 34))
                                    .foregroundStyle(Color.xcodeRust)
                                    .frame(width: 64, height: 64)
                                    .background(RoundedRectangle(cornerRadius: 14).fill(.quaternary.opacity(0.5)))
                                Text(t.name).font(.system(size: 12)).multilineTextAlignment(.center)
                            }
                            .frame(width: 136, height: 120)
                            .background(RoundedRectangle(cornerRadius: 10).fill(template == t ? Color.accentColor.opacity(0.25) : .clear))
                            .contentShape(Rectangle())
                            .onTapGesture { template = t }
                            .onTapGesture(count: 2) { template = t; next() }
                        }
                    }
                    .padding(20)
                }
                if let t = template ?? templates.first {
                    Text(t.detail).font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.bottom, 10)
                }
            } else {
                Divider()
                Form {
                    TextField("Product Name", text: $name)
                    Picker("Edition", selection: $edition) {
                        Text("2024").tag("2024")
                        Text("2021").tag("2021")
                        Text("2018").tag("2018")
                    }
                    Toggle("Create Git repository on my Mac", isOn: $createGit)
                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(Color.xcodeError)
                    }
                }
                .formStyle(.grouped)
                .frame(maxHeight: .infinity, alignment: .top)
            }
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if creating { ProgressView().controlSize(.small) }
                if step == 1 { Button("Previous") { step = 0 } }
                Button(step == 0 ? "Next" : "Next…") { next() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(step == 1 && !isValidName)
            }
            .padding(16)
        }
        .frame(width: 680, height: 480)
        .onAppear { if template == nil { template = templates.first } }
        .onChange(of: category) { _, _ in template = templates.first }
    }

    private var isValidName: Bool {
        !name.isEmpty && name.range(of: "^[A-Za-z][A-Za-z0-9_-]*$", options: .regularExpression) != nil
    }

    private func next() {
        if step == 0 {
            if template == nil { template = templates.first }
            if name.isEmpty { name = "my_app" }
            step = 1
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        panel.prompt = "Create"
        panel.message = "Choose a location for the new package"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        create(at: dest)
    }

    private func create(at dest: URL) {
        guard let t = template else { return }
        creating = true
        errorMessage = nil
        Task {
            let (ok, message) = await ProjectCreator.create(kind: t.kind, at: dest, edition: edition, git: createGit)
            creating = false
            if ok {
                dismiss()
                WindowRouter.shared.openProject(dest)
            } else {
                errorMessage = message
            }
        }
    }
}

/// Creates new Cargo packages for File > New > Project.
enum ProjectCreator {
    static func create(kind: ProjectTemplate.Kind, at dest: URL, edition: String, git: Bool) async -> (Bool, String) {
        guard let cargo = await MainActor.run(body: { AppSettings.shared.resolvedCargo }) else {
            return (false, "cargo was not found. Install Rust from https://rustup.rs")
        }
        let parent = dest.deletingLastPathComponent()
        let crateName = dest.lastPathComponent
        let vcs = git ? "git" : "none"
        var result: (status: Int32, stdout: String, stderr: String)
        do {
        switch kind {
        case .binary:
            result = await ProcessRunner.capture(cargo, ["new", "--bin", "--edition", edition, "--vcs", vcs, "--name", crateName.replacingOccurrences(of: "-", with: "_"), dest.path], in: parent)
        case .library, .procMacro, .wasm:
            result = await ProcessRunner.capture(cargo, ["new", "--lib", "--edition", edition, "--vcs", vcs, dest.path], in: parent)
            if result.status == 0 {
                let manifest = dest.appendingPathComponent("Cargo.toml")
                do {
                    var toml = try String(contentsOf: manifest, encoding: .utf8)
                    if kind == .procMacro {
                        toml = toml.replacingOccurrences(of: "[dependencies]", with: "[lib]\nproc-macro = true\n\n[dependencies]")
                        let lib = """
                        use proc_macro::TokenStream;

                        /// An attribute macro that returns its input unchanged.
                        #[proc_macro_attribute]
                        pub fn passthrough(_attr: TokenStream, item: TokenStream) -> TokenStream {
                            item
                        }

                        """
                        try lib.write(to: dest.appendingPathComponent("src/lib.rs"), atomically: true, encoding: .utf8)
                    } else if kind == .wasm {
                        toml = toml.replacingOccurrences(of: "[dependencies]", with: "[lib]\ncrate-type = [\"cdylib\", \"rlib\"]\n\n[dependencies]")
                    }
                    try toml.write(to: manifest, atomically: true, encoding: .utf8)
                }
            }
        case .workspace:
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            let manifest = """
            [workspace]
            resolver = "3"
            members = ["\(crateName)-app"]

            """
            try manifest.write(to: dest.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
            result = await ProcessRunner.capture(cargo, ["new", "--bin", "--edition", edition, "--vcs", "none", "\(crateName)-app"], in: dest)
            if git, result.status == 0, let gitPath = ShellEnvironment.which("git") {
                _ = await ProcessRunner.capture(gitPath, ["init"], in: dest)
                try "/target\n".write(to: dest.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
            }
        }
        } catch {
            return (false, error.localizedDescription)
        }
        return (result.status == 0, ANSIRenderer.stripped(result.stderr).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

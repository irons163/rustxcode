import SwiftUI

/// The project editor shown when the project root is selected (like Xcode's targets/settings editor).
struct ProjectEditorView: View {
    @Environment(Workspace.self) private var ws
    @State private var selection: String = "project"
    @State private var tab = 0
    @State private var showAddDependency = false
    @State private var newDependency = ""
    @State private var busy = false
    @State private var cargoOutput = ""
    @State private var depSelection: Set<String> = []

    private var package: CargoMetadata.Package? {
        ws.metadata?.members.first { $0.name == selection } ?? ws.metadata?.members.first
    }

    var body: some View {
        if let meta = ws.metadata {
            HStack(spacing: 0) {
                List(selection: $selection) {
                    Section("PROJECT") {
                        Label(ws.name, systemImage: "shippingbox.fill").tag("project")
                    }
                    Section("PACKAGES") {
                        ForEach(meta.members, id: \.id) { pkg in
                            Label(pkg.name, systemImage: "shippingbox").tag(pkg.name)
                        }
                    }
                    if let pkg = package {
                        Section("TARGETS") {
                            ForEach(pkg.targets, id: \.self) { t in
                                Label(t.name, systemImage: targetIcon(t)).tag("target:\(t.name):\(t.kind.joined())")
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .frame(width: 200)

                Divider()

                VStack(spacing: 0) {
                    Picker("", selection: $tab) {
                        Text("General").tag(0)
                        Text("Dependencies").tag(1)
                        Text("Features").tag(2)
                        Text("Build Settings").tag(3)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 460)
                    .padding(10)
                    Divider()
                    ScrollView {
                        Group {
                            switch tab {
                            case 0: general(meta)
                            case 1: dependencies
                            case 2: features
                            default: buildSettings
                            }
                        }
                        .padding(20)
                        .frame(maxWidth: 760, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 8) {
                if let err = ws.metadataError {
                    Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(Color.xcodeWarning)
                    Text("Unable to read Cargo metadata").font(.headline)
                    Text(err).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                    Button("Retry") { ws.loadMetadata() }
                } else if ws.hasCargoManifest {
                    ProgressView("Loading package…")
                } else {
                    Text("Not a Cargo package").font(.headline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func targetIcon(_ t: CargoMetadata.Target) -> String {
        if t.isBin { return "terminal" }
        if t.isLib { return "building.columns" }
        if t.isTest { return "checkmark.diamond" }
        if t.isExample { return "lightbulb" }
        if t.isBench { return "speedometer" }
        return "hammer"
    }

    @ViewBuilder
    private func general(_ meta: CargoMetadata) -> some View {
        if let pkg = package {
            SettingsSection("Identity") {
                LabeledContent("Package Name") { Text(pkg.name).textSelection(.enabled) }
                LabeledContent("Version") { Text(pkg.version) }
                LabeledContent("Edition") { Text(pkg.edition ?? "2015") }
                if let rv = pkg.rust_version { LabeledContent("Minimum Rust") { Text(rv) } }
                if let d = pkg.description { LabeledContent("Description") { Text(d) } }
                if let l = pkg.license { LabeledContent("License") { Text(l) } }
                if let a = pkg.authors, !a.isEmpty { LabeledContent("Authors") { Text(a.joined(separator: ", ")) } }
                if let r = pkg.repository { LabeledContent("Repository") { Link(r, destination: URL(string: r) ?? ws.rootURL) } }
            }
            SettingsSection("Targets") {
                ForEach(pkg.targets, id: \.self) { t in
                    LabeledContent {
                        HStack {
                            Text(URL(fileURLWithPath: t.src_path).relativePath(from: pkg.directory)).foregroundStyle(.secondary)
                            Button { ws.openFile(URL(fileURLWithPath: t.src_path), permanent: true) } label: { Image(systemName: "arrow.right.circle.fill") }
                                .iconHelp("Open Source File")
                                .buttonStyle(.plain)
                        }
                    } label: {
                        Label("\(t.name) — \(t.kindLabel)", systemImage: targetIcon(t))
                    }
                }
            }
            SettingsSection("Locations") {
                LabeledContent("Manifest") {
                    Button(pkg.manifest_path) { ws.openFile(URL(fileURLWithPath: pkg.manifest_path), permanent: true) }.buttonStyle(.link)
                }
                LabeledContent("Workspace Root") { Text(meta.workspace_root).foregroundStyle(.secondary).textSelection(.enabled) }
                LabeledContent("Target Directory") { Text(meta.target_directory).foregroundStyle(.secondary).textSelection(.enabled) }
            }
        }
    }

    private var dependencies: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let pkg = package {
                Table(pkg.dependencies, selection: $depSelection) {
                    TableColumn("Name") { d in Text(d.rename ?? d.name).fontWeight(.medium) }
                    TableColumn("Requirement") { d in Text(d.path != nil ? "path" : d.req).font(.system(.body, design: .monospaced)) }
                    TableColumn("Kind") { d in Text(d.kind ?? "normal") }
                    TableColumn("Optional") { d in Image(systemName: d.optional ? "checkmark" : "").foregroundStyle(.secondary) }
                    TableColumn("Features") { d in Text(d.features.joined(separator: ", ")).foregroundStyle(.secondary) }
                }
                .frame(minHeight: 260)
                .contextMenu(forSelectionType: CargoMetadata.Dependency.ID.self) { ids in
                    if let name = ids.first {
                        Button("Remove “\(name)”") { runCargo(["remove", "-p", pkg.name, name]) }
                        Button("View on docs.rs") { NSWorkspace.shared.open(URL(string: "https://docs.rs/\(name)")!) }
                    }
                }
                HStack {
                    Button { showAddDependency = true } label: { Image(systemName: "plus") }.iconHelp("Add Dependency")
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Update Dependencies") { runCargo(["update"]) }
                }
                if !cargoOutput.isEmpty {
                    Text(cargoOutput).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .alert("Add Package Dependency", isPresented: $showAddDependency) {
            TextField("crate name, e.g. serde --features derive", text: $newDependency)
            Button("Add Package") {
                let args = ShellWords.split(newDependency)
                if let pkg = package, !args.isEmpty { runCargo(["add", "-p", pkg.name] + args) }
                newDependency = ""
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Runs `cargo add`.")
        }
    }

    private var features: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let pkg = package {
                if pkg.features.isEmpty {
                    Text("This package declares no features.").foregroundStyle(.secondary)
                }
                ForEach(pkg.features.keys.sorted(), id: \.self) { f in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f).font(.system(.body, design: .monospaced)).fontWeight(.semibold)
                        Text(pkg.features[f]!.isEmpty ? "—" : pkg.features[f]!.joined(separator: ", "))
                            .foregroundStyle(.secondary).font(.system(size: 11))
                    }
                }
                Text("Choose features to build with in Product › Scheme › Edit Scheme… › Build.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
    }

    private var buildSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            let profiles = profileSections()
            if profiles.isEmpty {
                Text("No [profile.*] sections in Cargo.toml — Cargo defaults are used.").foregroundStyle(.secondary)
                SettingsSection("Defaults") {
                    LabeledContent("Debug (dev)") { Text("opt-level = 0, debug = true") }
                    LabeledContent("Release") { Text("opt-level = 3, debug = false") }
                }
            }
            ForEach(profiles, id: \.0) { name, body in
                SettingsSection(name) {
                    Text(body).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                }
            }
            Button("Edit Cargo.toml") {
                ws.openFile(ws.rootURL.appendingPathComponent("Cargo.toml"), permanent: true, focus: true)
            }
        }
    }

    private func profileSections() -> [(String, String)] {
        guard let text = try? String(contentsOf: ws.rootURL.appendingPathComponent("Cargo.toml"), encoding: .utf8) else { return [] }
        var result: [(String, String)] = []
        var current: String?
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") {
                if let c = current { result.append((c, lines.joined(separator: "\n"))) }
                current = t.hasPrefix("[profile.") ? t : nil
                lines = []
            } else if current != nil, !t.isEmpty {
                lines.append(t)
            }
        }
        if let c = current { result.append((c, lines.joined(separator: "\n"))) }
        return result
    }

    private func runCargo(_ args: [String]) {
        guard let cargo = AppSettings.shared.resolvedCargo else { return }
        busy = true
        Task {
            let r = await ProcessRunner.capture(cargo, args, in: ws.rootURL, timeout: 180)
            cargoOutput = ANSIRenderer.stripped(r.stderr + r.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
            busy = false
            ws.loadMetadata()
        }
    }
}

extension CargoMetadata.Dependency: Identifiable {
    var id: String { rename ?? name }
}

struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 6) { content }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.35)))
        }
        .padding(.bottom, 14)
    }
}

import SwiftUI
import AppKit

struct ArchiveItem: Identifiable, Hashable {
    var id: URL { url }
    var url: URL
    var name: String
    var package: String
    var version: String
    var date: Date
    var executable: String
    var commit: String
    var target: String
    var size: Int64

    var executableURL: URL { url.appendingPathComponent("Products").appendingPathComponent(executable) }

    static func load(_ url: URL) -> ArchiveItem? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let exe = info["Executable"] as? String ?? ""
        let size = (try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent("Products/\(exe)").path)[.size] as? Int64) ?? 0
        return ArchiveItem(url: url, name: info["Name"] as? String ?? url.lastPathComponent, package: info["Package"] as? String ?? "",
                           version: info["Version"] as? String ?? "", date: info["CreationDate"] as? Date ?? .distantPast,
                           executable: exe, commit: info["GitCommit"] as? String ?? "", target: info["Target"] as? String ?? "host", size: size)
    }

    /// All archives under the Archives folder, newest first.
    static func all(in root: URL = BuildController.archivesDirectory) -> [ArchiveItem] {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var result: [ArchiveItem] = []
        for case let url as URL in e where url.pathExtension == "rxarchive" {
            e.skipDescendants()
            if let item = load(url) { result.append(item) }
        }
        return result.sorted { $0.date > $1.date }
    }
}

/// Window > Organizer (⌥⇧⌘O): archives created with Product > Archive.
struct OrganizerView: View {
    @State private var archives: [ArchiveItem] = []
    @State private var package: String?
    @State private var selection: ArchiveItem.ID?
    @State private var message: String?

    private var packages: [String] { Array(Set(archives.map(\.package))).sorted() }
    private var shown: [ArchiveItem] { archives.filter { package == nil || $0.package == package } }
    private var selected: ArchiveItem? { archives.first { $0.id == selection } }

    var body: some View {
        NavigationSplitView {
            List(selection: $package) {
                Section("Archives") {
                    Label("All Products", systemImage: "archivebox").tag(String?.none)
                    ForEach(packages, id: \.self) { p in
                        Label(p, systemImage: "shippingbox").tag(String?.some(p))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
        } detail: {
            VStack(spacing: 0) {
                if shown.isEmpty {
                    EmptyStateView(title: "No Archives", subtitle: "Use Product › Archive to create one.")
                } else {
                    Table(shown, selection: $selection) {
                        TableColumn("Name") { a in Label(a.name, systemImage: "archivebox.fill") }
                        TableColumn("Creation Date") { a in Text(a.date.formatted(date: .abbreviated, time: .shortened)) }
                        TableColumn("Version") { a in Text(a.version) }
                        TableColumn("Target") { a in Text(a.target == "host" ? "My Mac" : a.target) }
                        TableColumn("Size") { a in Text(ByteCountFormatter.string(fromByteCount: a.size, countStyle: .file)) }
                    }
                    .contextMenu(forSelectionType: ArchiveItem.ID.self) { ids in
                        if let id = ids.first, let a = archives.first(where: { $0.id == id }) {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([a.url]) }
                            Button("Export…") { export(a) }
                            Divider()
                            Button("Delete Archive") { delete(a) }
                        }
                    } primaryAction: { ids in
                        if let id = ids.first { NSWorkspace.shared.activateFileViewerSelecting([id]) }
                    }
                }
                Divider()
                HStack {
                    if let a = selected {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.name).fontWeight(.semibold)
                            Text("\(a.executable) · \(a.commit.isEmpty ? "no git commit" : String(a.commit.prefix(10)))")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    } else if let message {
                        Text(message).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Show in Finder") { if let a = selected { NSWorkspace.shared.activateFileViewerSelecting([a.url]) } }
                        .disabled(selected == nil)
                    Button("Export…") { if let a = selected { export(a) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(selected == nil)
                }
                .padding(10)
            }
            .toolbar {
                ToolbarItem { Button { reload() } label: { Label("Refresh", systemImage: "arrow.clockwise") } }
            }
        }
        .frame(minWidth: 760, minHeight: 420)
        .onAppear(perform: reload)
    }

    private func reload() {
        archives = ArchiveItem.all()
        if selection == nil { selection = archives.first?.id }
    }

    /// Export the archived executable, either as-is or zipped.
    private func export(_ a: ArchiveItem) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(a.executable)-\(a.version).zip"
        panel.message = "Export a zip containing the executable. Choose a name without .zip to export the bare executable."
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            if dest.pathExtension == "zip" {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                p.arguments = ["-c", "-k", "--keepParent", a.executableURL.path, dest.path]
                try p.run()
                p.waitUntilExit()
                guard p.terminationStatus == 0 else {
                    message = "Export failed (ditto exited with status \(p.terminationStatus))."
                    return
                }
            } else {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: a.executableURL, to: dest)
            }
            message = "Exported to \(dest.path)"
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            message = error.localizedDescription
        }
    }

    private func delete(_ a: ArchiveItem) {
        NSWorkspace.shared.recycle([a.url]) { _, _ in
            DispatchQueue.main.async { reload() }
        }
    }
}

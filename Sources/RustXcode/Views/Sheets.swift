import SwiftUI

// MARK: - Scheme editor (⌘<)

struct SchemeEditorView: View {
    @Environment(Workspace.self) private var ws
    @Environment(\.dismiss) private var dismiss
    @State private var action = "Run"
    @State private var tab = 0

    private let actions: [(String, String)] = [("Build", "hammer"), ("Run", "play"), ("Test", "checkmark.diamond"), ("Analyze", "wand.and.stars")]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Scheme", selection: Binding(get: { ws.activeSchemeID ?? "" }, set: { ws.activeSchemeID = $0 })) {
                    ForEach(ws.schemes) { Text($0.displayName).tag($0.id) }
                }
                .frame(maxWidth: 320)
                Spacer()
            }
            .padding(12)
            Divider()
            if ws.activeScheme != nil {
                HStack(spacing: 0) {
                    List(selection: $action) {
                        ForEach(actions, id: \.0) { name, icon in
                            Label(name, systemImage: icon).tag(name)
                        }
                    }
                    .listStyle(.sidebar)
                    .frame(width: 170)
                    Divider()
                    VStack(spacing: 0) {
                        if action == "Run" {
                            Picker("", selection: $tab) {
                                Text("Info").tag(0); Text("Arguments").tag(1); Text("Options").tag(2)
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 300).padding(10)
                        }
                        Form { content }
                            .formStyle(.grouped)
                    }
                }
            } else {
                EmptyStateView(title: "No Scheme", subtitle: "Schemes are created from the Cargo targets in this package.")
            }
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 760, height: 520)
    }

    private func binding<T>(_ kp: WritableKeyPath<Scheme, T>) -> Binding<T> {
        Binding(get: { ws.activeScheme![keyPath: kp] }, set: { v in ws.updateActiveScheme { $0[keyPath: kp] = v } })
    }

    @ViewBuilder private var content: some View {
        switch action {
        case "Build":
            Section("Features") {
                TextField("Features", text: binding(\.features), prompt: Text("comma separated"))
                Toggle("All features", isOn: binding(\.allFeatures))
                Toggle("No default features", isOn: binding(\.noDefaultFeatures))
            }
            Section("Destination") {
                Picker("Target", selection: Binding(get: { ws.destination }, set: { ws.destination = $0 })) {
                    ForEach(ws.destinations) { Text($0.name).tag($0) }
                }
            }
        case "Run":
            switch tab {
            case 0:
                Section {
                    Picker("Build Configuration", selection: binding(\.runConfiguration)) {
                        ForEach(BuildConfiguration.allCases) { Text($0.rawValue).tag($0) }
                    }
                    LabeledContent("Executable") { Text(ws.activeScheme?.target ?? "") }
                    Toggle("Debug executable", isOn: binding(\.debugExecutable))
                }
            case 1:
                Section("Arguments Passed On Launch") {
                    ArgumentListEditor(items: binding(\.arguments))
                }
                Section("Environment Variables") {
                    EnvironmentEditor(items: binding(\.environment))
                }
            default:
                Section("Working Directory") {
                    Toggle("Use custom working directory", isOn: binding(\.useCustomWorkingDirectory))
                    HStack {
                        TextField("Directory", text: binding(\.workingDirectory))
                            .disabled(!(ws.activeScheme?.useCustomWorkingDirectory ?? false))
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            if panel.runModal() == .OK, let url = panel.url { ws.updateActiveScheme { $0.workingDirectory = url.path; $0.useCustomWorkingDirectory = true } }
                        }
                    }
                }
            }
        case "Test":
            Section {
                Picker("Build Configuration", selection: binding(\.testConfiguration)) {
                    ForEach(BuildConfiguration.allCases) { Text($0.rawValue).tag($0) }
                }
                Stepper("Test threads: \(ws.activeScheme?.testThreads == 0 ? "Automatic" : "\(ws.activeScheme?.testThreads ?? 0)")",
                        value: binding(\.testThreads), in: 0...64)
            }
            Section("Options") {
                Toggle("Code Coverage: gather coverage for all targets", isOn: binding(\.gatherCoverage))
                Text("Builds with -C instrument-coverage and shows line counts in the editor gutter (needs rustup's llvm-tools).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Arguments passed to the test harness") {
                ArgumentListEditor(items: binding(\.testArguments))
            }
        default:
            Section("Clippy") {
                TextField("Extra lint arguments", text: binding(\.clippyArguments), prompt: Text("-W clippy::pedantic"))
                Text("Product › Analyze (⇧⌘B) runs `cargo clippy` and reports lints as issues.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ArgumentListEditor: View {
    @Binding var items: [SchemeArgument]
    var body: some View {
        ForEach($items) { $item in
            HStack {
                Toggle("", isOn: $item.enabled).labelsHidden()
                TextField("Argument", text: $item.value).textFieldStyle(.plain).font(.system(.body, design: .monospaced))
                Button { items.removeAll { $0.id == item.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).iconHelp("Delete Argument")
            }
        }
        Button { items.append(SchemeArgument(value: "")) } label: { Label("Add Argument", systemImage: "plus") }
            .buttonStyle(.borderless)
    }
}

struct EnvironmentEditor: View {
    @Binding var items: [SchemeEnvironmentVariable]
    var body: some View {
        ForEach($items) { $item in
            HStack {
                Toggle("", isOn: $item.enabled).labelsHidden()
                TextField("Name", text: $item.name).textFieldStyle(.plain).font(.system(.body, design: .monospaced)).frame(width: 180)
                TextField("Value", text: $item.value).textFieldStyle(.plain).font(.system(.body, design: .monospaced))
                Button { items.removeAll { $0.id == item.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).iconHelp("Delete Variable")
            }
        }
        Button { items.append(SchemeEnvironmentVariable(name: "", value: "")) } label: { Label("Add Variable", systemImage: "plus") }
            .buttonStyle(.borderless)
    }
}

// MARK: - New File (⌘N)

struct FileTemplate: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var icon: String
    var detail: String
    var defaultName: String
    var ext: String
    var folderHint: String?
    var body: (String) -> String

    static func == (a: FileTemplate, b: FileTemplate) -> Bool { a.name == b.name }
    func hash(into h: inout Hasher) { h.combine(name) }

    static let all: [FileTemplate] = [
        FileTemplate(name: "Rust File", icon: "r.square.fill", detail: "An empty Rust module.", defaultName: "module", ext: "rs") { _ in "\n" },
        FileTemplate(name: "Module with Tests", icon: "checkmark.diamond.fill", detail: "A module with a #[cfg(test)] test module.", defaultName: "module", ext: "rs") { name in
            """
            //! \(name)

            pub fn example() -> u32 {
                42
            }

            #[cfg(test)]
            mod tests {
                use super::*;

                #[test]
                fn example_works() {
                    assert_eq!(example(), 42);
                }
            }

            """
        },
        FileTemplate(name: "Integration Test", icon: "testtube.2", detail: "A test crate in the tests/ directory.", defaultName: "integration", ext: "rs", folderHint: "tests") { _ in
            """
            #[test]
            fn it_works() {
                assert_eq!(2 + 2, 4);
            }

            """
        },
        FileTemplate(name: "Example", icon: "lightbulb.fill", detail: "A runnable example in examples/.", defaultName: "example", ext: "rs", folderHint: "examples") { _ in
            """
            fn main() {
                println!("Hello from an example!");
            }

            """
        },
        FileTemplate(name: "Binary", icon: "terminal.fill", detail: "An additional executable in src/bin/.", defaultName: "tool", ext: "rs", folderHint: "src/bin") { _ in
            """
            fn main() {
                println!("Hello, world!");
            }

            """
        },
        FileTemplate(name: "Benchmark", icon: "speedometer", detail: "A benchmark in benches/.", defaultName: "bench", ext: "rs", folderHint: "benches") { _ in
            "fn main() {}\n"
        },
        FileTemplate(name: "Build Script", icon: "hammer.fill", detail: "build.rs at the package root.", defaultName: "build", ext: "rs", folderHint: "") { _ in
            """
            fn main() {
                println!("cargo::rerun-if-changed=build.rs");
            }

            """
        },
        FileTemplate(name: "Markdown File", icon: "doc.richtext.fill", detail: "A Markdown document.", defaultName: "README", ext: "md") { name in "# \(name)\n\n" },
        FileTemplate(name: "TOML File", icon: "gearshape.fill", detail: "A TOML configuration file.", defaultName: "config", ext: "toml") { _ in "" },
        FileTemplate(name: "Empty File", icon: "doc", detail: "An empty file.", defaultName: "untitled", ext: "") { _ in "" },
    ]
}

struct NewFileView: View {
    @Environment(Workspace.self) private var ws
    @Environment(\.dismiss) private var dismiss
    @State private var template: FileTemplate = FileTemplate.all[0]
    @State private var name = ""
    @State private var step = 0
    @State private var addModDecl = true

    private var folder: URL {
        if let hint = template.folderHint { return hint.isEmpty ? ws.rootURL : ws.rootURL.appendingPathComponent(hint) }
        if let f = ws.newFileFolder { return f }
        if let sel = ws.navigatorSelection { return sel.isDirectoryURL ? sel : sel.deletingLastPathComponent() }
        return ws.rootURL.appendingPathComponent("src")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(step == 0 ? "Choose a template for your new file:" : "Choose options for your new file:")
                .font(.system(size: 13, weight: .semibold))
                .padding(16)
            Divider()
            if step == 0 {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(130), spacing: 12), count: 4), spacing: 14) {
                        ForEach(FileTemplate.all) { t in
                            VStack(spacing: 6) {
                                Image(systemName: t.icon).font(.system(size: 30)).foregroundStyle(Color.xcodeRust)
                                    .frame(width: 56, height: 56)
                                Text(t.name).font(.system(size: 11)).multilineTextAlignment(.center)
                            }
                            .frame(width: 120, height: 100)
                            .background(RoundedRectangle(cornerRadius: 8).fill(template == t ? Color.accentColor.opacity(0.25) : .clear))
                            .contentShape(Rectangle())
                            .onTapGesture { template = t }
                            .onTapGesture(count: 2) { template = t; next() }
                        }
                    }
                    .padding(16)
                }
                Text(template.detail).font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 8)
            } else {
                Form {
                    TextField("Name", text: $name)
                    LabeledContent("Location") { Text(folder.relativePath(from: ws.rootURL).isEmpty ? ws.name : folder.relativePath(from: ws.rootURL)).foregroundStyle(.secondary) }
                    if template.ext == "rs" && template.folderHint == nil {
                        Toggle("Add `mod \(sanitized)` declaration to the parent module", isOn: $addModDecl)
                    }
                }
                .formStyle(.grouped)
                Spacer()
            }
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if step == 1 { Button("Previous") { step = 0 } }
                Button(step == 0 ? "Next" : "Create") { next() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(step == 1 && sanitized.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 620, height: 440)
    }

    private var sanitized: String {
        name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ".\(template.ext)", with: "")
    }

    private func next() {
        if step == 0 { step = 1; name = template.defaultName; return }
        let fileName = template.ext.isEmpty ? sanitized : "\(sanitized).\(template.ext)"
        let created = ws.createFile(named: fileName, in: folder, contents: template.body(sanitized))
        if created != nil, addModDecl, template.ext == "rs", template.folderHint == nil {
            ws.addModDeclaration(sanitized, inFolder: folder)
        }
        dismiss()
    }

}

// MARK: - Commit (⌥⌘C)

struct CommitView: View {
    @Environment(Workspace.self) private var ws
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<URL> = []
    @State private var focus: URL?
    @State private var diff = ""
    @State private var message = ""
    @State private var push = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                List(selection: $focus) {
                    Section("\(ws.git.changes.count) Changed Files") {
                        ForEach(ws.git.changes) { c in
                            HStack {
                                Toggle("", isOn: Binding(get: { selected.contains(c.url) }, set: { v in if v { selected.insert(c.url) } else { selected.remove(c.url) } }))
                                    .labelsHidden()
                                FileIcon(url: c.url)
                                Text(c.url.relativePath(from: ws.rootURL)).lineLimit(1)
                                Spacer()
                                Text(c.status.rawValue).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                            }
                            .tag(c.url)
                        }
                    }
                }
                .frame(minWidth: 240, idealWidth: 280)
                ScrollView([.vertical, .horizontal]) {
                    Text(diffAttributed)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .background(Color(nsColor: EditorTheme.background))
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $message)
                    .font(.system(size: 12))
                    .frame(height: 70)
                    .overlay(alignment: .topLeading) {
                        if message.isEmpty { Text("Enter commit message here").foregroundStyle(.tertiary).padding(6).allowsHitTesting(false) }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
                if let error { Text(error).font(.caption).foregroundStyle(Color.xcodeError).lineLimit(3) }
                HStack {
                    Toggle("Push to remote", isOn: $push)
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Commit \(selected.count) File\(selected.count == 1 ? "" : "s")") { commit() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(selected.isEmpty || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                }
            }
            .padding(12)
        }
        .frame(width: 900, height: 600)
        .onAppear { selected = Set(ws.git.changes.map(\.url)); focus = ws.git.changes.first?.url }
        .task(id: focus) { await loadDiff() }
    }

    private var diffAttributed: AttributedString {
        var out = AttributedString()
        for line in diff.components(separatedBy: "\n") {
            var a = AttributedString(line + "\n")
            if line.hasPrefix("+") && !line.hasPrefix("+++") { a.foregroundColor = .green; a.backgroundColor = Color.green.opacity(0.08) }
            else if line.hasPrefix("-") && !line.hasPrefix("---") { a.foregroundColor = Color.xcodeError; a.backgroundColor = Color.red.opacity(0.08) }
            else if line.hasPrefix("@@") { a.foregroundColor = .secondary }
            out.append(a)
        }
        return out
    }

    private func loadDiff() async {
        guard let url = focus, let git = ShellEnvironment.which("git") else { diff = ""; return }
        if ws.git.statuses[url] == .untracked {
            diff = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").components(separatedBy: "\n").map { "+" + $0 }.joined(separator: "\n")
            return
        }
        let r = await ProcessRunner.capture(git, ["diff", "--no-color", "HEAD", "--", url.path], in: ws.rootURL)
        diff = r.stdout.isEmpty ? "(no textual changes)" : r.stdout
    }

    private func commit() {
        busy = true
        let files = Array(selected)
        let msg = message
        Task {
            let (ok, out) = await ws.git.commit(message: msg, files: files)
            if ok && push { await ws.git.push() }
            busy = false
            if ok { dismiss() } else { error = out }
        }
    }
}

// MARK: - Library (⇧⌘L)

struct CodeSnippet: Identifiable {
    var id: String { title }
    var title: String
    var summary: String
    var code: String

    static let all: [CodeSnippet] = [
        CodeSnippet(title: "Function", summary: "A free function.", code: "fn <#name#>(<#parameters#>) -> <#ReturnType#> {\n    <#body#>\n}"),
        CodeSnippet(title: "Struct", summary: "A struct with derived traits.", code: "#[derive(Debug, Clone, PartialEq)]\npub struct <#Name#> {\n    <#field#>: <#Type#>,\n}"),
        CodeSnippet(title: "Enum", summary: "An enum with variants.", code: "#[derive(Debug, Clone, Copy, PartialEq, Eq)]\npub enum <#Name#> {\n    <#Variant#>,\n}"),
        CodeSnippet(title: "impl Block", summary: "Inherent implementation with a constructor.", code: "impl <#Type#> {\n    pub fn new(<#parameters#>) -> Self {\n        <#body#>\n    }\n}"),
        CodeSnippet(title: "Trait", summary: "A trait definition.", code: "pub trait <#Name#> {\n    fn <#method#>(&self) -> <#ReturnType#>;\n}"),
        CodeSnippet(title: "impl Display", summary: "Implement std::fmt::Display.", code: "impl std::fmt::Display for <#Type#> {\n    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {\n        write!(f, \"<#format#>\")\n    }\n}"),
        CodeSnippet(title: "match", summary: "A match expression.", code: "match <#value#> {\n    <#pattern#> => <#expression#>,\n    _ => <#default#>,\n}"),
        CodeSnippet(title: "if let", summary: "Conditional pattern binding.", code: "if let Some(<#name#>) = <#optional#> {\n    <#body#>\n}"),
        CodeSnippet(title: "for loop", summary: "Iterate over a collection.", code: "for <#item#> in <#collection#> {\n    <#body#>\n}"),
        CodeSnippet(title: "Test Module", summary: "A #[cfg(test)] module with a test.", code: "#[cfg(test)]\nmod tests {\n    use super::*;\n\n    #[test]\n    fn <#test_name#>() {\n        <#body#>\n    }\n}"),
        CodeSnippet(title: "Test Function", summary: "A #[test] function.", code: "#[test]\nfn <#test_name#>() {\n    assert_eq!(<#left#>, <#right#>);\n}"),
        CodeSnippet(title: "main with Result", summary: "A fallible main function.", code: "fn main() -> Result<(), Box<dyn std::error::Error>> {\n    <#body#>\n    Ok(())\n}"),
        CodeSnippet(title: "Error Enum", summary: "A custom error type.", code: "#[derive(Debug)]\npub enum <#Name#>Error {\n    <#Variant#>(<#Type#>),\n}\n\nimpl std::fmt::Display for <#Name#>Error {\n    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {\n        write!(f, \"{self:?}\")\n    }\n}\n\nimpl std::error::Error for <#Name#>Error {}"),
        CodeSnippet(title: "Thread Spawn", summary: "Spawn a thread and join it.", code: "let handle = std::thread::spawn(move || {\n    <#body#>\n});\nhandle.join().unwrap();"),
        CodeSnippet(title: "MARK", summary: "A jump bar section marker.", code: "// MARK: - <#Section#>"),
    ]
}

struct LibraryView: View {
    @Environment(Workspace.self) private var ws
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""
    @State private var selection: String?
    @FocusState private var focused: Bool

    private var snippets: [CodeSnippet] {
        CodeSnippet.all.filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) || $0.summary.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "curlybraces.square").foregroundStyle(.secondary)
                TextField("Snippets", text: $filter).textFieldStyle(.plain).font(.system(size: 15)).focused($focused)
                    .onSubmit { insert(selection ?? snippets.first?.id) }
            }
            .padding(12)
            Divider()
            HSplitView {
                List(snippets, selection: $selection) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.title).fontWeight(.medium)
                        Text(s.summary).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .tag(s.id)
                    .onTapGesture(count: 2) { insert(s.id) }
                }
                .frame(minWidth: 220)
                ScrollView {
                    if let s = CodeSnippet.all.first(where: { $0.id == (selection ?? snippets.first?.id) }) {
                        Text(MarkdownView.highlight(s.code, language: .rust, size: 12))
                            .textSelection(.enabled)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(minWidth: 300)
                .background(Color(nsColor: EditorTheme.background))
            }
            Divider()
            HStack {
                Text("Double-click a snippet to insert it at the cursor.").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Insert") { insert(selection ?? snippets.first?.id) }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 720, height: 460)
        .onAppear { focused = true }
    }

    private func insert(_ id: String?) {
        guard let id, let snippet = CodeSnippet.all.first(where: { $0.id == id }), let tv = ws.activeDocument?.textView else { dismiss(); return }
        tv.insertSnippet(snippet.code)
        dismiss()
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
    }
}

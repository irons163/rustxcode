import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ThemeSettings().tabItem { Label("Themes", systemImage: "paintpalette") }
            TextEditingSettings().tabItem { Label("Text Editing", systemImage: "character.cursor.ibeam") }
            KeyBindingsSettings().tabItem { Label("Key Bindings", systemImage: "keyboard") }
            LocationsSettings().tabItem { Label("Locations", systemImage: "externaldrive") }
        }
        .frame(width: 760, height: 560)
    }
}

private struct GeneralSettings: View {
    @Bindable private var s = AppSettings.shared
    var body: some View {
        Form {
            Section("Issues") {
                Toggle("Show live issues", isOn: $s.showLiveIssues)
                Picker("Live checking command", selection: $s.checkCommand) {
                    Text("cargo check").tag("check")
                    Text("cargo clippy").tag("clippy")
                }
                Text("rust-analyzer runs this on save to find errors and warnings without a full build.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Language Server") {
                Toggle("Enable rust-analyzer (code completion, Quick Help, jump to definition)", isOn: $s.enableRustAnalyzer)
            }
            Section("Project Navigator") {
                Toggle("Hide the target folder", isOn: $s.hideTargetFolder)
            }
            Section("Launch") {
                Toggle("Show the Welcome window when RustXcode launches", isOn: $s.showWelcomeAtLaunch)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ThemeSettings: View {
    @Bindable private var s = AppSettings.shared
    @Bindable private var themes = ThemeManager.shared
    @State private var selection: String = ThemeManager.shared.darkThemeID

    private var selected: ThemeDefinition? { themes.theme(selection) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Picker("Appearance", selection: $s.theme) {
                    Text("Match System").tag(AppSettings.ThemeChoice.automatic)
                    Text("Always Light").tag(AppSettings.ThemeChoice.light)
                    Text("Always Dark").tag(AppSettings.ThemeChoice.dark)
                }
                .fixedSize()
                Picker("Light", selection: $themes.lightThemeID) {
                    ForEach(themes.allThemes) { Text($0.name).tag($0.id) }
                }
                .fixedSize()
                Picker("Dark", selection: $themes.darkThemeID) {
                    ForEach(themes.allThemes) { Text($0.name).tag($0.id) }
                }
                .fixedSize()
            }
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    List(selection: $selection) {
                        ForEach(themes.allThemes) { t in
                            HStack {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color(nsColor: t.color(.background)))
                                    .overlay(Text("Aa").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(Color(nsColor: t.color(.keyword))))
                                    .frame(width: 26, height: 16)
                                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(.separator))
                                Text(t.name).lineLimit(1)
                                Spacer()
                                if t.builtIn { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.tertiary) }
                            }
                            .tag(t.id)
                        }
                    }
                    .listStyle(.bordered)
                    HStack(spacing: 4) {
                        Button { if let t = selected { selection = themes.duplicate(t).id } } label: { Image(systemName: "plus.square.on.square") }
                            .iconHelp("Duplicate Theme")
                        Button { if let t = selected, !t.builtIn { themes.delete(t.id); selection = themes.darkThemeID } } label: { Image(systemName: "minus") }
                            .disabled(selected?.builtIn ?? true)
                            .iconHelp("Delete Theme")
                        Spacer()
                    }
                    .buttonStyle(.borderless)
                    .padding(4)
                }
                .frame(width: 200)
                Divider().padding(.horizontal, 8)
                if let t = selected {
                    VStack(alignment: .leading, spacing: 6) {
                        if t.builtIn {
                            Text("Built-in themes can't be edited. Duplicate this theme to customize it.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            TextField("Name", text: Binding(get: { t.name }, set: { v in themes.update(t.id) { $0.name = v } }))
                                .textFieldStyle(.roundedBorder)
                        }
                        ScrollView {
                            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                                ForEach(ThemeKey.allCases) { key in
                                    GridRow {
                                        ColorPicker("", selection: Binding(
                                            get: { Color(nsColor: t.color(key)) },
                                            set: { themes.setColor(t.id, key, NSColor($0)) }), supportsOpacity: true)
                                            .labelsHidden()
                                            .disabled(t.builtIn)
                                        Text(key.title)
                                            .font(.system(size: 11, weight: key.isSyntax ? .regular : .medium))
                                            .foregroundStyle(key.isSyntax ? Color(nsColor: t.color(key)) : .primary)
                                            .padding(.horizontal, 4)
                                            .background(key.isSyntax ? Color(nsColor: t.color(.background)) : .clear)
                                    }
                                }
                            }
                        }
                        ThemePreview(theme: t, size: CGFloat(s.fontSize))
                    }
                }
            }
            HStack {
                Text("Font: SF Mono").foregroundStyle(.secondary)
                Stepper("\(Int(s.fontSize)) pt", value: $s.fontSize, in: 8...36, step: 1)
                Spacer()
                Text("Line spacing")
                Slider(value: $s.lineHeight, in: 1.0...1.6, step: 0.05).frame(width: 140)
                Text(String(format: "%.2f", s.lineHeight)).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.system(size: 12))
        }
        .padding(16)
    }
}

/// Renders sample Rust code with a theme's colors.
struct ThemePreview: View {
    let theme: ThemeDefinition
    let size: CGFloat

    var body: some View {
        let code = """
        /// A greeting.
        #[derive(Debug)]
        struct Greeter { name: String }
        fn greet(g: &Greeter) -> String {
            let count: u32 = 42; // MARK: demo
            format!("Hello, {}! {count}", g.name)
        }
        """
        let ns = code as NSString
        let attr = NSMutableAttributedString(string: code, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: min(size, 13), weight: .regular),
            .foregroundColor: theme.color(.text),
        ])
        for t in Lexer.tokenize(ns, language: .rust) where t.kind != .identifier && t.kind != .punctuation && t.kind != .plain {
            let key: ThemeKey
            switch t.kind {
            case .keyword: key = .keyword
            case .string: key = .string
            case .character: key = .character
            case .number: key = .number
            case .comment: key = .comment
            case .docComment: key = .docComment
            case .mark: key = .mark
            case .url: key = .url
            case .attribute, .lifetime: key = .attribute
            case .macro: key = .preprocessor
            case .typeDeclaration: key = .typeDeclaration
            case .otherDeclaration: key = .otherDeclaration
            case .projectType: key = .projectType
            case .otherType: key = .otherType
            case .otherFunction, .otherConstant, .otherVariable: key = .otherFunction
            default: key = .projectFunction
            }
            attr.addAttribute(.foregroundColor, value: theme.color(key), range: t.range)
        }
        return Text(AttributedString(attr))
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: theme.color(.background)))
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

private struct KeyBindingsSettings: View {
    @Bindable private var bindings = KeyBindings.shared
    @State private var filter = ""

    private var commands: [CommandInfo] {
        CommandRegistry.all.filter { c in
            filter.isEmpty || c.title.localizedCaseInsensitiveContains(filter) || c.menu.localizedCaseInsensitiveContains(filter)
                || (bindings.binding(c.id)?.display.localizedCaseInsensitiveContains(filter) ?? false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Filter", text: $filter).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                Spacer()
                Button("Reset to Defaults") { bindings.resetAll() }
            }
            Table(commands) {
                TableColumn("Command") { c in
                    HStack(spacing: 4) {
                        Text(c.title)
                        if bindings.isCustomized(c.id) { Text("(edited)").foregroundStyle(.secondary).font(.system(size: 10)) }
                    }
                }
                TableColumn("Menu") { c in Text(c.menu).foregroundStyle(.secondary) }
                TableColumn("Key") { c in
                    HStack(spacing: 4) {
                        ShortcutRecorder(binding: bindings.binding(c.id)) { bindings.set(c.id, $0) }
                            .frame(width: 110, height: 20)
                        let conflicts = bindings.conflicts(for: c.id)
                        if !conflicts.isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.xcodeWarning)
                                .help("Also used by: " + conflicts.map(\.title).joined(separator: ", "))
                        }
                        if bindings.isCustomized(c.id) {
                            Button { bindings.reset(c.id) } label: { Image(systemName: "arrow.uturn.backward") }
                                .buttonStyle(.borderless).iconHelp("Restore default")
                        }
                    }
                }
                .width(170)
            }
            Text("Click a shortcut and press new keys. Delete clears it, Esc cancels.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
    }
}

private struct TextEditingSettings: View {
    @Bindable private var s = AppSettings.shared
    var body: some View {
        Form {
            Section("Display") {
                Toggle("Line numbers", isOn: $s.showLineNumbers)
                Toggle("Highlight current line", isOn: $s.highlightCurrentLine)
                Toggle("Wrap lines to editor width", isOn: $s.wrapLines)
                HStack {
                    Toggle("Page guide at column", isOn: $s.showPageGuide)
                    TextField("", value: $s.pageGuideColumn, format: .number).frame(width: 50)
                }
            }
            Section("Editing") {
                Toggle("Automatically insert closing braces and quotes", isOn: $s.autoCloseBrackets)
                Toggle("Suggest completions while typing", isOn: $s.suggestCompletionsWhileTyping)
                Toggle("Show documentation in completions", isOn: $s.showDocumentationInCompletions)
                Toggle("Automatically trim trailing whitespace", isOn: $s.trimTrailingWhitespace)
            }
            Section("Indentation") {
                Picker("Prefer indent using", selection: $s.useSpaces) {
                    Text("Spaces").tag(true)
                    Text("Tabs").tag(false)
                }
                Stepper("Tab width: \(s.tabWidth) spaces", value: $s.tabWidth, in: 1...16)
                Stepper("Indent width: \(s.indentWidth) spaces", value: $s.indentWidth, in: 1...16)
            }
        }
        .formStyle(.grouped)
    }
}

private struct LocationsSettings: View {
    @Bindable private var s = AppSettings.shared
    var body: some View {
        Form {
            Section("Toolchain") {
                LabeledContent("cargo") {
                    TextField("", text: $s.cargoPath, prompt: Text(ShellEnvironment.which("cargo") ?? "not found"))
                }
                LabeledContent("rust-analyzer") {
                    TextField("", text: $s.rustAnalyzerPath, prompt: Text(ShellEnvironment.which("rust-analyzer") ?? "not found"))
                }
                LabeledContent("lldb-dap") {
                    Text(DebuggerModel.dapPath ?? "not found (install Xcode)").foregroundStyle(.secondary).textSelection(.enabled)
                }
                Text("Leave empty to use the tools found on your login shell's PATH.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

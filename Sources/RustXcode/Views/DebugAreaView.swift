import SwiftUI
import AppKit

struct DebugAreaView: View {
    @Environment(Workspace.self) private var ws
    @State private var showVariables = true
    @State private var showConsole = true
    @State private var variablesFilter = ""
    @AppStorage("debugVariablesFilter") private var variablesScope = VariablesFilter.auto

    var body: some View {
        VStack(spacing: 0) {
            DebugBar()
            Divider()
            HStack(spacing: 0) {
                if showVariables {
                    VariablesView(filter: variablesFilter, scope: variablesScope)
                        .frame(minWidth: 180, idealWidth: 300, maxWidth: showConsole ? 420 : .infinity)
                    if showConsole { Divider() }
                }
                if showConsole {
                    ConsoleView(model: ws.console, revision: ws.console.revision)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            HStack(spacing: 8) {
                if showVariables {
                    AddWatchButton()
                    Menu(variablesScope.rawValue) {
                        Picker("Variables", selection: $variablesScope) {
                            ForEach(VariablesFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    }
                        .menuStyle(.borderlessButton).fixedSize().font(.system(size: 11))
                    NavigatorFilterField(text: $variablesFilter)
                        .frame(maxWidth: 220)
                }
                Spacer()
                if showConsole {
                    @Bindable var console = ws.console
                    Menu(console.output.rawValue) {
                        Picker("Output", selection: $console.output) {
                            ForEach(ConsoleModel.OutputFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    }
                    .menuStyle(.borderlessButton).fixedSize().font(.system(size: 11))
                    NavigatorFilterField(text: $console.filter)
                        .frame(maxWidth: 220)
                    Button { ws.console.clear() } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).iconHelp("Clear console (⌘K)")
                }
                Divider().frame(height: 14)
                Button { showVariables.toggle(); if !showVariables && !showConsole { showConsole = true } } label: {
                    Image(systemName: "rectangle.lefthalf.filled").foregroundStyle(showVariables ? Color.accentColor : .secondary)
                }
                .buttonStyle(.borderless).iconHelp("Show the Variables view")
                Button { showConsole.toggle(); if !showVariables && !showConsole { showVariables = true } } label: {
                    Image(systemName: "rectangle.righthalf.filled").foregroundStyle(showConsole ? Color.accentColor : .secondary)
                }
                .buttonStyle(.borderless).iconHelp("Show the Console")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

/// Top bar of the debug area with Xcode's debugger controls.
struct DebugBar: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        let dbg = ws.debugger
        HStack(spacing: 10) {
            Button { ws.toggleDebugArea() } label: { Image(systemName: "chevron.down.square") }
                .iconHelp("Hide the debug area (⇧⌘Y)")
            Divider().frame(height: 14)
            Button { ws.breakpointsActive.toggle() } label: {
                Image(systemName: "arrowshape.right.fill")
                    .foregroundStyle(ws.breakpointsActive ? Color.accentColor : .secondary)
            }
            .iconHelp(ws.breakpointsActive ? "Deactivate breakpoints (⌘Y)" : "Activate breakpoints (⌘Y)")
            Button { dbg.isStopped ? dbg.continueExecution() : dbg.pause() } label: {
                Image(systemName: dbg.isStopped ? "play.fill" : "pause.fill")
            }
            .disabled(!dbg.isActive)
            .iconHelp(dbg.isStopped ? "Continue program execution (⌃⌘Y)" : "Pause program execution (⌃⌘Y)")
            Button { dbg.stepOver() } label: { Image(systemName: "arrowshape.turn.up.right") }
                .disabled(!dbg.isStopped).iconHelp("Step over (F6)")
            Button { dbg.stepInto() } label: { Image(systemName: "arrow.down.to.line") }
                .disabled(!dbg.isStopped).iconHelp("Step into (F7)")
            Button { dbg.stepOut() } label: { Image(systemName: "arrow.up.to.line") }
                .disabled(!dbg.isStopped).iconHelp("Step out (F8)")
            Divider().frame(height: 14)
            if let frame = dbg.selectedFrame {
                HStack(spacing: 4) {
                    Image(systemName: "shippingbox").foregroundStyle(.secondary)
                    Text(ws.activeScheme?.displayName ?? ws.name)
                    Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary)
                    Text(verbatim: "Thread \(dbg.stoppedThreadID ?? 1)")
                    Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary)
                    Text(frame.name).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: 11))
            } else if ws.build.isProgramRunning || dbg.isActive {
                Text("Running \(ws.activeScheme?.displayName ?? "")…").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .buttonStyle(.borderless)
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(height: 26)
    }
}

struct VariablesView: View {
    @Environment(Workspace.self) private var ws
    let filter: String
    let scope: VariablesFilter

    var body: some View {
        let dbg = ws.debugger
        if dbg.isStopped && (!dbg.variables.isEmpty || !dbg.watches.isEmpty) {
            List {
                ForEach(dbg.watches, id: \.self) { expr in
                    if let v = dbg.watchResults[expr] {
                        VariableRow(variable: v, isWatch: true)
                    } else {
                        HStack(spacing: 4) {
                            SymbolBadge(letter: "E", color: Color(nsColor: NSColor(hex: 0x8E6CC9)), size: 13)
                            Text(expr).font(.system(size: 11, design: .monospaced))
                            Text("= …").foregroundStyle(.tertiary)
                        }
                    }
                }
                ForEach(scope.apply(to: dbg.variables, nearbyCode: dbg.nearbyCode).filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) { v in
                    VariableRow(variable: v)
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 18)
        } else {
            Text(dbg.isActive ? (dbg.isStopped ? "No Variables" : "Running") : "")
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct VariableRow: View {
    @Environment(Workspace.self) private var ws
    let variable: DebugVariable
    var isWatch = false
    @State private var expanded = false

    var body: some View {
        if variable.hasChildren {
            DisclosureGroup(isExpanded: $expanded) {
                ForEach(ws.debugger.children[variable.reference] ?? []) { child in
                    VariableRow(variable: child)
                }
            } label: { label }
            .onChange(of: expanded) { _, e in if e { ws.debugger.loadChildren(variable) } }
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: 4) {
            if isWatch {
                SymbolBadge(letter: "E", color: Color(nsColor: NSColor(hex: 0x8E6CC9)), size: 13)
            } else {
                SymbolBadge(letter: variable.isGroup ? "G" : "L", color: Color(nsColor: NSColor(hex: 0x3FA79B)), size: 13)
            }
            Text(variable.name).font(.system(size: 11, design: .monospaced)).fontWeight(.medium)
            if let t = variable.type, !t.isEmpty {
                Text("(\(t))").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            }
            Text("=").foregroundStyle(.tertiary)
            Text(variable.value).font(.system(size: 11, design: .monospaced)).lineLimit(1).textSelection(.enabled)
        }
        .contextMenu {
            Button("Copy Value") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(variable.value, forType: .string)
            }
            Button("Print Description") { ws.debugger.evaluateREPL("frame variable \(variable.name)") }
            if isWatch {
                Button("Delete Expression") { ws.debugger.removeWatch(variable.name) }
            } else {
                Button("Watch “\(variable.name)”") { ws.debugger.addWatch(variable.name) }
            }
        }
    }
}

// MARK: - Console

final class ConsoleTextView: NSTextView {
    weak var model: ConsoleModel?

    override func keyDown(with event: NSEvent) {
        guard let model else { return super.keyDown(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .control, event.charactersIgnoringModifiers == "d" { model.sendEOF(); return }
        if flags == .control, event.charactersIgnoringModifiers == "c" { model.inputHandler?("\u{03}"); return }
        if model.acceptsInput || model.debuggerCommandHandler != nil {
            // Keep typing at the end of the console.
            let end = (string as NSString).length
            if selectedRange().location < model.outputEnd { setSelectedRange(NSRange(location: end, length: 0)) }
        }
        super.keyDown(with: event)
    }

    override func insertNewline(_ sender: Any?) {
        guard let model, model.acceptsInput || model.debuggerCommandHandler != nil else { return }
        model.submitInput()
        scrollToEndOfDocument(nil)
    }

    override func paste(_ sender: Any?) {
        guard let model, model.acceptsInput || model.debuggerCommandHandler != nil else { return }
        setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
        super.paste(sender)
    }
}

struct ConsoleView: NSViewRepresentable {
    let model: ConsoleModel
    let revision: Int

    func makeNSView(context: Context) -> NSScrollView {
        let storage = model.storage
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let tv = ConsoleTextView(frame: .zero, textContainer: container)
        tv.model = model
        tv.isEditable = true
        tv.isRichText = false
        tv.allowsUndo = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.font = ConsoleModel.font
        tv.typingAttributes = [.font: ConsoleModel.font, .foregroundColor: NSColor.labelColor]
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.usesFindBar = true
        tv.delegate = context.coordinator
        tv.backgroundColor = .textBackgroundColor
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = tv
        scroll.borderType = .noBorder
        context.coordinator.textView = tv
        ConsoleRegistry.views[ObjectIdentifier(model)] = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        if context.coordinator.revision != revision {
            context.coordinator.revision = revision
            tv.scrollToEndOfDocument(nil)
        }
        applyFilter(tv)
    }

    private func applyFilter(_ tv: NSTextView) {
        guard let lm = tv.layoutManager else { return }
        let ns = model.storage.string as NSString
        let full = NSRange(location: 0, length: ns.length)
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)
        guard !model.filter.isEmpty else { return }
        var search = NSRange(location: 0, length: ns.length)
        while true {
            let r = ns.range(of: model.filter, options: .caseInsensitive, range: search)
            if r.location == NSNotFound { break }
            lm.addTemporaryAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.4), forCharacterRange: r)
            search = NSRange(location: NSMaxRange(r), length: ns.length - NSMaxRange(r))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: ConsoleModel
        weak var textView: NSTextView?
        var revision = -1
        init(model: ConsoleModel) { self.model = model }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            MainActor.assumeIsolated { model.canEdit(range: affectedCharRange) }
        }
    }
}

@MainActor
enum ConsoleRegistry {
    static var views: [ObjectIdentifier: NSTextView] = [:]
}

extension Workspace {
    func focusConsole() {
        guard let tv = ConsoleRegistry.views[ObjectIdentifier(console)] else { return }
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
    }
}

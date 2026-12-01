import SwiftUI
import AppKit

private func fkey(_ code: Int) -> KeyEquivalent { KeyEquivalent(Character(UnicodeScalar(UInt32(code))!)) }

/// Send an editor action to the first responder (the focused code editor).
@MainActor
private func editorAction(_ selector: Selector) {
    NSApp.sendAction(selector, to: nil, from: nil)
}

@MainActor
private func textFinder(_ action: NSTextFinder.Action) {
    let item = NSMenuItem()
    item.tag = action.rawValue
    NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: item)
}

/// Menu bar laid out like Xcode: File, Edit, View, Find, Navigate, Editor, Product, Debug, Integrate, Window, Help.
struct AppCommands: Commands {
    @FocusedValue(\.workspace) private var ws: Workspace?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    /// The code editor (or its find bar) has focus, as opposed to a log or the console.
    private var usesEditorFind: Bool {
        if ws?.findBar.isVisible == true { return true }
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if responder is CodeTextView { return true }
        return !(responder is NSTextView) && ws?.activeDocument != nil
    }

    var body: some Commands {
        // Commands are evaluated at launch, before any window exists; this lets AppKit
        // entry points (command-line paths, Finder "Open With") open windows.
        let _ = WindowRouter.shared.registerFromCommands(open: openWindow, dismiss: dismissWindow)
        // MARK: File
        CommandGroup(replacing: .newItem) {
            Menu("New") {
                Button("File…") { ws?.newFileFolder = nil; ws?.showNewFileSheet = true }
                    .keyboardShortcut(KeyBindings.shared.shortcut("file.file"))
                    .disabled(ws == nil)
                Button("Project…") { openWindow(id: WindowID.newProject) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("file.project"))
                Divider()
                Button("Editor") { ws?.addEditor(axis: .horizontal) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("file.editor"))
                    .disabled(ws == nil)
                Button("Editor Below") { ws?.addEditor(axis: .vertical) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("file.editorBelow"))
                    .disabled(ws == nil)
                Button("Group") {
                    if let ws { ws.createFolder(in: ws.navigatorSelection.flatMap { $0.isDirectoryURL ? $0 : $0.deletingLastPathComponent() } ?? ws.rootURL) }
                }
                .keyboardShortcut(KeyBindings.shared.shortcut("file.group"))
                .disabled(ws == nil)
            }
            Button("Open…") { WindowRouter.shared.showOpenPanel() }
                .keyboardShortcut(KeyBindings.shared.shortcut("file.open"))
            Menu("Open Recent") {
                ForEach(RecentProjects.shared.urls, id: \.self) { url in
                    Button(url.lastPathComponent) { WindowRouter.shared.openProject(url) }
                }
                Divider()
                Button("Clear Menu") { RecentProjects.shared.clear() }
            }
            Button("Open Quickly…") { ws?.showOpenQuickly = true }
                .keyboardShortcut(KeyBindings.shared.shortcut("file.openQuickly"))
                .disabled(ws == nil)
            Divider()
            Button("Close Tab") { _ = ws?.closeActiveTab() }
                .disabled(ws?.activeTabID == nil)
            Button("Close Editor") { ws?.closeEditor() }
                .keyboardShortcut(KeyBindings.shared.shortcut("file.closeEditor"))
                .disabled((ws?.panes.count ?? 1) < 2)
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut(KeyBindings.shared.shortcut("file.closeWindow"))
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { ws?.saveActive() }
                .keyboardShortcut(KeyBindings.shared.shortcut("file.save"))
                .disabled(ws?.activeDocument == nil)
            Button("Save All") { ws?.saveAll() }
                .keyboardShortcut(KeyBindings.shared.shortcut("file.saveAll"))
                .disabled(ws == nil)
            Button("Revert to Saved") {
                if let ws, let doc = ws.activeDocument { do { try doc.revertToDisk() } catch { ws.presentError(error) } }
            }
            .disabled(ws?.activeDocument?.isDirty != true)
            Divider()
            Button("Show in Finder") {
                if let url = ws?.activeDocument?.url ?? ws?.rootURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .disabled(ws == nil)
        }

        // MARK: View
        CommandGroup(replacing: .sidebar) {
            Menu("Navigators") {
                Button(ws?.columnVisibility == .detailOnly ? "Show Navigator" : "Hide Navigator") { ws?.toggleNavigator() }
                    .keyboardShortcut(KeyBindings.shared.shortcut("view.showHideNavigator"))
                Divider()
                ForEach(NavigatorKind.allCases) { kind in
                    Button(kind.title) { ws?.showNavigator(kind) }
                        .keyboardShortcut(KeyBindings.shared.shortcut("view.navigator.\(kind.rawValue)"))
                }
            }
            .disabled(ws == nil)
            Menu("Debug Area") {
                Button(ws?.showDebugArea == true ? "Hide Debug Area" : "Show Debug Area") { ws?.toggleDebugArea() }
                    .keyboardShortcut(KeyBindings.shared.shortcut("view.showHideDebugArea"))
                Button("Activate Console") { ws?.showDebugArea = true; ws?.focusConsole() }
                    .keyboardShortcut(KeyBindings.shared.shortcut("view.activateConsole"))
            }
            .disabled(ws == nil)
            Menu("Inspectors") {
                Button(ws?.showInspector == true ? "Hide Inspector" : "Show Inspector") { ws?.toggleInspector() }
                    .keyboardShortcut(KeyBindings.shared.shortcut("view.showHideInspector"))
                Divider()
                ForEach(InspectorKind.allCases) { kind in
                    Button(kind.title) { ws?.showInspector = true; ws?.inspector = kind }
                        .keyboardShortcut(KeyBindings.shared.shortcut("view.inspector.\(kind.rawValue)"))
                }
            }
            .disabled(ws == nil)
            Divider()
            Button("Show Library") { ws?.showLibrary = true }
                .keyboardShortcut(KeyBindings.shared.shortcut("view.showLibrary"))
                .disabled(ws == nil)
            Divider()
        }

        // MARK: Find
        CommandMenu("Find") {
            Button("Find in Project…") { ws?.find.mode = .find; ws?.showNavigator(.find); ws?.find.focusToken += 1 }
                .keyboardShortcut(KeyBindings.shared.shortcut("find.findInProject"))
            Button("Find and Replace in Project…") { ws?.find.mode = .replace; ws?.showNavigator(.find); ws?.find.focusToken += 1 }
                .keyboardShortcut(KeyBindings.shared.shortcut("find.findAndReplaceInProject"))
            Divider()
            Button("Find…") { if usesEditorFind { ws?.showFindBar(replace: false) } else { textFinder(.showFindInterface) } }
                .keyboardShortcut(KeyBindings.shared.shortcut("find.find"))
            Button("Find and Replace…") { if usesEditorFind { ws?.showFindBar(replace: true) } else { textFinder(.showReplaceInterface) } }
                .keyboardShortcut(KeyBindings.shared.shortcut("find.findAndReplace"))
            Button("Find Next") { if ws?.findBar.isVisible == true { ws?.findBar.next() } else { textFinder(.nextMatch) } }
                .keyboardShortcut(KeyBindings.shared.shortcut("find.findNext"))
            Button("Find Previous") { if ws?.findBar.isVisible == true { ws?.findBar.previous() } else { textFinder(.previousMatch) } }
                .keyboardShortcut(KeyBindings.shared.shortcut("find.findPrevious"))
            Button("Hide Find Bar") { ws?.findBar.hide() }
                .disabled(ws?.findBar.isVisible != true)
            Divider()
            Button("Use Selection for Find") {
                if usesEditorFind {
                    ws?.findBar.useSelection()
                    if ws?.findBar.isVisible != true { ws?.showFindBar(replace: false) }
                } else { textFinder(.setSearchString) }
            }
                .keyboardShortcut(KeyBindings.shared.shortcut("find.useSelectionForFind"))
            Button("Find Selected Symbol in Workspace") {
                if let doc = ws?.activeDocument, let tv = doc.textView,
                   let r = tv.identifierRange(at: tv.selectedRange().location) {
                    ws?.findInWorkspace(doc.nsText.substring(with: r))
                }
            }
            .keyboardShortcut(KeyBindings.shared.shortcut("find.findSelectedSymbolInWorkspace"))
        }

        // MARK: Navigate
        CommandMenu("Navigate") {
            Button("Reveal in Project Navigator") { if let url = ws?.activeDocument?.url { ws?.revealInNavigator(url) } }
                .keyboardShortcut(KeyBindings.shared.shortcut("navigate.revealInProjectNavigator"))
            Divider()
            Button("Jump to Definition") {
                if let doc = ws?.activeDocument, let tv = doc.textView { ws?.jumpToDefinition(in: doc, at: tv.selectedRange().location) }
            }
            .keyboardShortcut(KeyBindings.shared.shortcut("navigate.jumpToDefinition"))
            Button("Show Quick Help") {
                if let doc = ws?.activeDocument, let tv = doc.textView { ws?.showQuickHelpPopover(in: doc, at: tv.selectedRange().location) }
            }
            .keyboardShortcut(KeyBindings.shared.shortcut("navigate.showQuickHelp"))
            Divider()
            Button("Go Back") { ws?.goBack() }
                .keyboardShortcut(KeyBindings.shared.shortcut("navigate.goBack"))
            Button("Go Forward") { ws?.goForward() }
                .keyboardShortcut(KeyBindings.shared.shortcut("navigate.goForward"))
            Divider()
            Button("Jump to Next Issue") { ws?.jumpToNextIssue(forward: true) }
                .keyboardShortcut(KeyBindings.shared.shortcut("navigate.jumpToNextIssue"))
            Button("Jump to Previous Issue") { ws?.jumpToNextIssue(forward: false) }
                .keyboardShortcut(KeyBindings.shared.shortcut("navigate.jumpToPreviousIssue"))
            Divider()
            Button("Show Document Items") { ws?.showDocumentItems = true }
                .keyboardShortcut(KeyBindings.shared.shortcut("navigate.showDocumentItems"))
            Button("Jump to Line…") { ws?.showGoToLine = true }
                .keyboardShortcut(KeyBindings.shared.shortcut("navigate.jumpToLine"))
            Divider()
            Button("Move Focus to Next Editor") { ws?.focusNextEditor() }
                .keyboardShortcut(KeyBindings.shared.shortcut("navigate.moveFocusToNextEditor"))
                .disabled((ws?.panes.count ?? 1) < 2)
            Button("Select Next Tab") { ws?.selectTab(offset: 1) }
                .keyboardShortcut(KeyBindings.shared.shortcut("navigate.selectNextTab"))
            Button("Select Previous Tab") { ws?.selectTab(offset: -1) }
                .keyboardShortcut(KeyBindings.shared.shortcut("navigate.selectPreviousTab"))
        }

        // MARK: Editor
        CommandMenu("Editor") {
            Button("Show Completions") { editorAction(#selector(NSTextView.complete(_:))) }
                .keyboardShortcut(KeyBindings.shared.shortcut("editor.showCompletions"))
            Divider()
            Menu("Structure") {
                Button("Re-Indent") { editorAction(#selector(CodeTextView.reindentSelection(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.reIndent"))
                Button("Shift Left") { editorAction(#selector(CodeTextView.shiftLeft(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.shiftLeft"))
                Button("Shift Right") { editorAction(#selector(CodeTextView.shiftRight(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.shiftRight"))
                Button("Move Line Up") { editorAction(#selector(CodeTextView.moveLineUp(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.moveLineUp"))
                Button("Move Line Down") { editorAction(#selector(CodeTextView.moveLineDown(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.moveLineDown"))
                Divider()
                Button("Comment Selection") { editorAction(#selector(CodeTextView.toggleComment(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.commentSelection"))
            }
            Menu("Code Folding") {
                Button("Fold") { editorAction(#selector(CodeTextView.foldCurrentBlock(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.fold"))
                Button("Unfold") { editorAction(#selector(CodeTextView.unfoldCurrentBlock(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.unfold"))
                Divider()
                Button("Fold Methods & Functions") { editorAction(#selector(CodeTextView.foldMethodsAndFunctions(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.foldMethodsAndFunctions"))
                Button("Fold Comment Blocks") { editorAction(#selector(CodeTextView.foldCommentBlocks(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.foldCommentBlocks"))
                Button("Unfold All") { editorAction(#selector(CodeTextView.unfoldAllBlocks(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.unfoldAll"))
            }
            Button("Duplicate") { editorAction(#selector(CodeTextView.duplicateSelection(_:))) }
                .keyboardShortcut(KeyBindings.shared.shortcut("editor.duplicate"))
            Button("Format File") { ws?.formatActiveDocument() }
                .keyboardShortcut(KeyBindings.shared.shortcut("editor.formatFile"))
            Divider()
            Menu("Refactor") {
                Button("Rename…") {
                    if let doc = ws?.activeDocument, let tv = doc.textView { ws?.beginRename(in: doc, at: tv.selectedRange().location) }
                }
            }
            Button("Edit All in Scope") { ws?.editAllInScope() }
                .keyboardShortcut(KeyBindings.shared.shortcut("editor.editAllInScope"))
            Menu("Selection") {
                Button("Select Next Occurrence") { editorAction(#selector(CodeTextView.selectNextOccurrence(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.selectNextOccurrence"))
                Button("Select Previous Occurrence") { editorAction(#selector(CodeTextView.selectPreviousOccurrence(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.selectPreviousOccurrence"))
                Divider()
                Button("Add Cursor Above") { editorAction(#selector(CodeTextView.addCursorAbove(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.addCursorAbove"))
                Button("Add Cursor Below") { editorAction(#selector(CodeTextView.addCursorBelow(_:))) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("editor.addCursorBelow"))
            }
            Divider()
            Button("Select Next Placeholder") { editorAction(#selector(CodeTextView.selectNextPlaceholderAction(_:))) }
                .keyboardShortcut(KeyBindings.shared.shortcut("editor.selectNextPlaceholder"))
            Button("Select Previous Placeholder") { editorAction(#selector(CodeTextView.selectPreviousPlaceholderAction(_:))) }
                .keyboardShortcut(KeyBindings.shared.shortcut("editor.selectPreviousPlaceholder"))
            Divider()
            Menu("Font Size") {
                Button("Increase") { AppSettings.shared.increaseFontSize() }.keyboardShortcut(KeyBindings.shared.shortcut("editor.increase"))
                Button("Decrease") { AppSettings.shared.decreaseFontSize() }.keyboardShortcut(KeyBindings.shared.shortcut("editor.decrease"))
                Button("Reset") { AppSettings.shared.resetFontSize() }.keyboardShortcut(KeyBindings.shared.shortcut("editor.reset"))
            }
            Toggle("Code Coverage", isOn: Binding(get: { AppSettings.shared.showCodeCoverage }, set: { AppSettings.shared.showCodeCoverage = $0 }))
            Toggle("Authors", isOn: Binding(get: { AppSettings.shared.showAuthors }, set: { AppSettings.shared.showAuthors = $0 }))
                .keyboardShortcut(KeyBindings.shared.shortcut("editor.authors"))
            Button("Show Code Review") { ws?.openComparison() }
                .keyboardShortcut(KeyBindings.shared.shortcut("editor.showCodeReview"))
                .disabled(ws?.activeDocument == nil)
            Toggle("Minimap", isOn: Binding(get: { AppSettings.shared.showMinimap }, set: { AppSettings.shared.showMinimap = $0 }))
                .keyboardShortcut(KeyBindings.shared.shortcut("editor.minimap"))
            Toggle("Wrap Lines", isOn: Binding(get: { AppSettings.shared.wrapLines }, set: { AppSettings.shared.wrapLines = $0 }))
            Toggle("Show Line Numbers", isOn: Binding(get: { AppSettings.shared.showLineNumbers }, set: { AppSettings.shared.showLineNumbers = $0 }))
        }

        // MARK: Product
        CommandMenu("Product") {
            Button("Run") { ws?.build.run() }
                .keyboardShortcut(KeyBindings.shared.shortcut("product.run"))
            Button("Test") { ws?.build.test() }
                .keyboardShortcut(KeyBindings.shared.shortcut("product.test"))
            Button("Analyze") { ws?.build.analyze() }
                .keyboardShortcut(KeyBindings.shared.shortcut("product.analyze"))
            Divider()
            Button("Build") { ws?.build.build() }
                .keyboardShortcut(KeyBindings.shared.shortcut("product.build"))
            Button("Build Documentation") { ws?.build.buildDocumentation() }
                .keyboardShortcut(KeyBindings.shared.shortcut("product.buildDocumentation"))
            Button("Archive") { ws?.build.archive() }
                .disabled(ws?.activeScheme?.isRunnable != true)
            Button("Clean Build Folder…") { ws?.build.clean() }
                .keyboardShortcut(KeyBindings.shared.shortcut("product.cleanBuildFolder"))
            Button("Stop") { ws?.build.stop() }
                .keyboardShortcut(KeyBindings.shared.shortcut("product.stop"))
                .disabled(!(ws?.build.isBusy ?? false))
            Divider()
            Menu("Perform Action") {
                Button("Run Without Building") { ws?.build.run(withoutBuilding: true) }
                    .keyboardShortcut(KeyBindings.shared.shortcut("product.runWithoutBuilding"))
                Button("Test Without Building") { ws?.build.test() }
                    .keyboardShortcut(KeyBindings.shared.shortcut("product.testWithoutBuilding"))
            }
            Divider()
            Menu("Scheme") {
                if let ws {
                    ForEach(ws.schemes) { scheme in
                        Button(scheme.displayName) { ws.activeSchemeID = scheme.id }
                    }
                    Divider()
                }
                Button("Edit Scheme…") { ws?.showSchemeEditor = true }
                    .keyboardShortcut(KeyBindings.shared.shortcut("product.editScheme"))
            }
            Menu("Destination") {
                if let ws {
                    ForEach(ws.destinations) { d in
                        Button(d.name) { ws.destination = d }
                    }
                }
            }
            Divider()
            Button("Restart rust-analyzer") { ws?.lsp.restart() }
        }

        // MARK: Debug
        CommandMenu("Debug") {
            Button(ws?.debugger.isStopped == true ? "Continue" : "Pause") {
                if ws?.debugger.isStopped == true { ws?.debugger.continueExecution() } else { ws?.debugger.pause() }
            }
            .keyboardShortcut(KeyBindings.shared.shortcut("debug.pauseContinue"))
            .disabled(!(ws?.debugger.isActive ?? false))
            Button("Step Over") { ws?.debugger.stepOver() }
                .keyboardShortcut(KeyBindings.shared.shortcut("debug.stepOver"))
                .disabled(!(ws?.debugger.isStopped ?? false))
            Button("Step Into") { ws?.debugger.stepInto() }
                .keyboardShortcut(KeyBindings.shared.shortcut("debug.stepInto"))
                .disabled(!(ws?.debugger.isStopped ?? false))
            Button("Step Out") { ws?.debugger.stepOut() }
                .keyboardShortcut(KeyBindings.shared.shortcut("debug.stepOut"))
                .disabled(!(ws?.debugger.isStopped ?? false))
            Divider()
            Menu("Breakpoints") {
                Button("Add Breakpoint at Current Line") { ws?.addBreakpointAtCurrentLine() }
                    .keyboardShortcut(KeyBindings.shared.shortcut("debug.addBreakpointAtCurrentLine"))
                Button(ws?.breakpointsActive == false ? "Activate Breakpoints" : "Deactivate Breakpoints") { ws?.breakpointsActive.toggle() }
                    .keyboardShortcut(KeyBindings.shared.shortcut("debug.activateDeactivateBreakpoints"))
                Divider()
                Button("Delete All Breakpoints") { ws?.breakpoints = [] }
            }
            Toggle("Stop on Rust Panic", isOn: Binding(get: { ws?.debugger.stopOnPanic ?? true }, set: { ws?.debugger.stopOnPanic = $0 }))
            Divider()
            Button("Clear Console") { ws?.console.clear() }
                .keyboardShortcut(KeyBindings.shared.shortcut("debug.clearConsole"))
        }

        // MARK: Integrate
        CommandMenu("Integrate") {
            Button("Commit…") { ws?.showCommitSheet = true }
                .keyboardShortcut(KeyBindings.shared.shortcut("integrate.commit"))
                .disabled(!(ws?.git.isRepository ?? false))
            Button("Push…") { Task { await ws?.git.push() } }
                .disabled(!(ws?.git.isRepository ?? false))
            Button("Pull…") { Task { await ws?.git.pull() } }
                .keyboardShortcut(KeyBindings.shared.shortcut("integrate.pull"))
                .disabled(!(ws?.git.isRepository ?? false))
            Button("Fetch Changes") { Task { await ws?.git.fetch() } }
                .disabled(!(ws?.git.isRepository ?? false))
            Divider()
            Button("Refresh File Status") { ws?.git.refresh() }
            if ws?.git.isRepository == false {
                Button("New Git Repository…") { Task { await ws?.git.initRepository() } }
            }
        }

        // MARK: Help
        CommandGroup(replacing: .help) {
            Link("The Rust Programming Language", destination: URL(string: "https://doc.rust-lang.org/book/")!)
            Link("Rust Standard Library", destination: URL(string: "https://doc.rust-lang.org/std/")!)
            Link("The Cargo Book", destination: URL(string: "https://doc.rust-lang.org/cargo/")!)
            Link("Rust by Example", destination: URL(string: "https://doc.rust-lang.org/rust-by-example/")!)
            Divider()
            Link("docs.rs", destination: URL(string: "https://docs.rs")!)
            Link("crates.io", destination: URL(string: "https://crates.io")!)
            Link("rust-analyzer Manual", destination: URL(string: "https://rust-analyzer.github.io/book/")!)
        }
    }
}


/// Window menu additions (kept separate: a Commands builder takes at most ten items).
struct WindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(before: .windowList) {
            Button("Organizer") { openWindow(id: WindowID.organizer) }
                .keyboardShortcut(KeyBindings.shared.shortcut("window.organizer"))
            Divider()
        }
    }
}

import Foundation

/// Every menu command with a keyboard shortcut, and its default (Xcode) binding.
/// Generated from AppCommands; keep both in sync.
enum CommandRegistry {
    static let all: [CommandInfo] = fixed + navigators + inspectors

    private static func b(_ key: String, _ m: KeyModifiers) -> KeyBinding { KeyBinding(key: key, modifiers: m) }

    private static let fixed: [CommandInfo] = [
        CommandInfo(id: "file.file", title: "File…", menu: "File › New", defaultBinding: b("n", [.command])),
        CommandInfo(id: "file.project", title: "Project…", menu: "File › New", defaultBinding: b("n", [.command, .shift])),
        CommandInfo(id: "file.editor", title: "Editor", menu: "File › New", defaultBinding: b("t", [.command, .control])),
        CommandInfo(id: "file.editorBelow", title: "Editor Below", menu: "File › New", defaultBinding: b("t", [.command, .control, .option])),
        CommandInfo(id: "file.group", title: "Group", menu: "File › New", defaultBinding: b("n", [.command, .option])),
        CommandInfo(id: "file.open", title: "Open…", menu: "File", defaultBinding: b("o", [.command])),
        CommandInfo(id: "file.openQuickly", title: "Open Quickly…", menu: "File", defaultBinding: b("o", [.command, .shift])),
        CommandInfo(id: "file.closeEditor", title: "Close Editor", menu: "File", defaultBinding: b("w", [.command, .control, .shift])),
        CommandInfo(id: "file.closeWindow", title: "Close Window", menu: "File", defaultBinding: b("w", [.command, .shift])),
        CommandInfo(id: "file.save", title: "Save", menu: "File", defaultBinding: b("s", [.command])),
        CommandInfo(id: "file.saveAll", title: "Save All", menu: "File", defaultBinding: b("s", [.command, .option])),
        CommandInfo(id: "view.showHideNavigator", title: "Show/Hide Navigator", menu: "View › Navigators", defaultBinding: b("0", [.command])),
        CommandInfo(id: "view.showHideDebugArea", title: "Show/Hide Debug Area", menu: "View › Debug Area", defaultBinding: b("y", [.command, .shift])),
        CommandInfo(id: "view.activateConsole", title: "Activate Console", menu: "View › Debug Area", defaultBinding: b("c", [.command, .shift])),
        CommandInfo(id: "view.showHideInspector", title: "Show/Hide Inspector", menu: "View › Inspectors", defaultBinding: b("0", [.command, .option])),
        CommandInfo(id: "view.showLibrary", title: "Show Library", menu: "View", defaultBinding: b("l", [.command, .shift])),
        CommandInfo(id: "find.findInProject", title: "Find in Project…", menu: "Find", defaultBinding: b("f", [.command, .shift])),
        CommandInfo(id: "find.findAndReplaceInProject", title: "Find and Replace in Project…", menu: "Find", defaultBinding: b("f", [.command, .shift, .option])),
        CommandInfo(id: "find.find", title: "Find…", menu: "Find", defaultBinding: b("f", [.command])),
        CommandInfo(id: "find.findAndReplace", title: "Find and Replace…", menu: "Find", defaultBinding: b("f", [.command, .option])),
        CommandInfo(id: "find.findNext", title: "Find Next", menu: "Find", defaultBinding: b("g", [.command])),
        CommandInfo(id: "find.findPrevious", title: "Find Previous", menu: "Find", defaultBinding: b("g", [.command, .shift])),
        CommandInfo(id: "find.useSelectionForFind", title: "Use Selection for Find", menu: "Find", defaultBinding: b("e", [.command])),
        CommandInfo(id: "find.findSelectedSymbolInWorkspace", title: "Find Selected Symbol in Workspace", menu: "Find", defaultBinding: b("f", [.command, .shift, .control])),
        CommandInfo(id: "navigate.revealInProjectNavigator", title: "Reveal in Project Navigator", menu: "Navigate", defaultBinding: b("j", [.command, .shift])),
        CommandInfo(id: "navigate.jumpToDefinition", title: "Jump to Definition", menu: "Navigate", defaultBinding: b("j", [.command, .control])),
        CommandInfo(id: "navigate.showQuickHelp", title: "Show Quick Help", menu: "Navigate", defaultBinding: b("h", [.command, .control, .shift])),
        CommandInfo(id: "navigate.goBack", title: "Go Back", menu: "Navigate", defaultBinding: b("←", [.command, .control])),
        CommandInfo(id: "navigate.goForward", title: "Go Forward", menu: "Navigate", defaultBinding: b("→", [.command, .control])),
        CommandInfo(id: "navigate.jumpToNextIssue", title: "Jump to Next Issue", menu: "Navigate", defaultBinding: b("'", [.command])),
        CommandInfo(id: "navigate.jumpToPreviousIssue", title: "Jump to Previous Issue", menu: "Navigate", defaultBinding: b("\"", [.command])),
        CommandInfo(id: "navigate.showDocumentItems", title: "Show Document Items", menu: "Navigate", defaultBinding: b("6", [.control])),
        CommandInfo(id: "navigate.jumpToLine", title: "Jump to Line…", menu: "Navigate", defaultBinding: b("l", [.command])),
        CommandInfo(id: "navigate.moveFocusToNextEditor", title: "Move Focus to Next Editor", menu: "Navigate", defaultBinding: b("`", [.command, .option])),
        CommandInfo(id: "navigate.selectNextTab", title: "Select Next Tab", menu: "Navigate", defaultBinding: b("}", [.command])),
        CommandInfo(id: "navigate.selectPreviousTab", title: "Select Previous Tab", menu: "Navigate", defaultBinding: b("{", [.command])),
        CommandInfo(id: "editor.showCompletions", title: "Show Completions", menu: "Editor", defaultBinding: b("Space", [.control])),
        CommandInfo(id: "editor.reIndent", title: "Re-Indent", menu: "Editor › Structure", defaultBinding: b("i", [.control])),
        CommandInfo(id: "editor.shiftLeft", title: "Shift Left", menu: "Editor › Structure", defaultBinding: b("[", [.command])),
        CommandInfo(id: "editor.shiftRight", title: "Shift Right", menu: "Editor › Structure", defaultBinding: b("]", [.command])),
        CommandInfo(id: "editor.moveLineUp", title: "Move Line Up", menu: "Editor › Structure", defaultBinding: b("[", [.command, .option])),
        CommandInfo(id: "editor.moveLineDown", title: "Move Line Down", menu: "Editor › Structure", defaultBinding: b("]", [.command, .option])),
        CommandInfo(id: "editor.commentSelection", title: "Comment Selection", menu: "Editor › Structure", defaultBinding: b("/", [.command])),
        CommandInfo(id: "editor.fold", title: "Fold", menu: "Editor › Code Folding", defaultBinding: b("←", [.command, .option])),
        CommandInfo(id: "editor.unfold", title: "Unfold", menu: "Editor › Code Folding", defaultBinding: b("→", [.command, .option])),
        CommandInfo(id: "editor.foldMethodsAndFunctions", title: "Fold Methods & Functions", menu: "Editor › Code Folding", defaultBinding: b("←", [.command, .option, .shift])),
        CommandInfo(id: "editor.foldCommentBlocks", title: "Fold Comment Blocks", menu: "Editor › Code Folding", defaultBinding: b("←", [.command, .control, .shift])),
        CommandInfo(id: "editor.unfoldAll", title: "Unfold All", menu: "Editor › Code Folding", defaultBinding: b("→", [.command, .option, .shift])),
        CommandInfo(id: "editor.duplicate", title: "Duplicate", menu: "Editor", defaultBinding: b("d", [.command])),
        CommandInfo(id: "editor.formatFile", title: "Format File", menu: "Editor", defaultBinding: b("i", [.control, .shift])),
        CommandInfo(id: "editor.editAllInScope", title: "Edit All in Scope", menu: "Editor", defaultBinding: b("e", [.command, .control])),
        CommandInfo(id: "editor.selectNextOccurrence", title: "Select Next Occurrence", menu: "Editor › Selection", defaultBinding: b("e", [.command, .option])),
        CommandInfo(id: "editor.selectPreviousOccurrence", title: "Select Previous Occurrence", menu: "Editor › Selection", defaultBinding: b("e", [.command, .option, .shift])),
        CommandInfo(id: "editor.addCursorAbove", title: "Add Cursor Above", menu: "Editor › Selection", defaultBinding: b("↑", [.control, .shift])),
        CommandInfo(id: "editor.addCursorBelow", title: "Add Cursor Below", menu: "Editor › Selection", defaultBinding: b("↓", [.control, .shift])),
        CommandInfo(id: "editor.selectNextPlaceholder", title: "Select Next Placeholder", menu: "Editor", defaultBinding: b("/", [.control])),
        CommandInfo(id: "editor.selectPreviousPlaceholder", title: "Select Previous Placeholder", menu: "Editor", defaultBinding: b("/", [.control, .shift])),
        CommandInfo(id: "editor.increase", title: "Increase", menu: "Editor › Font Size", defaultBinding: b("+", [.command])),
        CommandInfo(id: "editor.decrease", title: "Decrease", menu: "Editor › Font Size", defaultBinding: b("-", [.command])),
        CommandInfo(id: "editor.reset", title: "Reset", menu: "Editor › Font Size", defaultBinding: b("0", [.command, .control])),
        CommandInfo(id: "editor.authors", title: "Authors", menu: "Editor", defaultBinding: b("a", [.command, .control, .shift])),
        CommandInfo(id: "editor.showCodeReview", title: "Show Code Review", menu: "Editor", defaultBinding: b("↩", [.command, .option, .shift])),
        CommandInfo(id: "editor.minimap", title: "Minimap", menu: "Editor", defaultBinding: b("m", [.command, .control, .shift])),
        CommandInfo(id: "product.run", title: "Run", menu: "Product", defaultBinding: b("r", [.command])),
        CommandInfo(id: "product.test", title: "Test", menu: "Product", defaultBinding: b("u", [.command])),
        CommandInfo(id: "window.organizer", title: "Organizer", menu: "Window", defaultBinding: b("o", [.command, .option, .shift])),
        CommandInfo(id: "product.analyze", title: "Analyze", menu: "Product", defaultBinding: b("b", [.command, .shift])),
        CommandInfo(id: "product.build", title: "Build", menu: "Product", defaultBinding: b("b", [.command])),
        CommandInfo(id: "product.buildDocumentation", title: "Build Documentation", menu: "Product", defaultBinding: b("d", [.command, .control, .shift])),
        CommandInfo(id: "product.cleanBuildFolder", title: "Clean Build Folder…", menu: "Product", defaultBinding: b("k", [.command, .shift])),
        CommandInfo(id: "product.stop", title: "Stop", menu: "Product", defaultBinding: b(".", [.command])),
        CommandInfo(id: "product.runWithoutBuilding", title: "Run Without Building", menu: "Product › Perform Action", defaultBinding: b("r", [.command, .control])),
        CommandInfo(id: "product.testWithoutBuilding", title: "Test Without Building", menu: "Product › Perform Action", defaultBinding: b("u", [.command, .control])),
        CommandInfo(id: "product.editScheme", title: "Edit Scheme…", menu: "Product › Scheme", defaultBinding: b("<", [.command])),
        CommandInfo(id: "debug.pauseContinue", title: "Pause/Continue", menu: "Debug", defaultBinding: b("y", [.command, .control])),
        CommandInfo(id: "debug.stepOver", title: "Step Over", menu: "Debug", defaultBinding: b("F6", [])),
        CommandInfo(id: "debug.stepInto", title: "Step Into", menu: "Debug", defaultBinding: b("F7", [])),
        CommandInfo(id: "debug.stepOut", title: "Step Out", menu: "Debug", defaultBinding: b("F8", [])),
        CommandInfo(id: "debug.addBreakpointAtCurrentLine", title: "Add Breakpoint at Current Line", menu: "Debug › Breakpoints", defaultBinding: b("\\", [.command])),
        CommandInfo(id: "debug.activateDeactivateBreakpoints", title: "Activate/Deactivate Breakpoints", menu: "Debug › Breakpoints", defaultBinding: b("y", [.command])),
        CommandInfo(id: "debug.clearConsole", title: "Clear Console", menu: "Debug", defaultBinding: b("k", [.command])),
        CommandInfo(id: "integrate.commit", title: "Commit…", menu: "Integrate", defaultBinding: b("c", [.command, .option])),
        CommandInfo(id: "integrate.pull", title: "Pull…", menu: "Integrate", defaultBinding: b("x", [.command, .option])),
    ]

    private static let navigators: [CommandInfo] = NavigatorKind.allCases.map {
        CommandInfo(id: "view.navigator.\($0.rawValue)", title: "\($0.title) Navigator", menu: "View › Navigators", defaultBinding: b("\($0.rawValue + 1)", [.command]))
    }

    private static let inspectors: [CommandInfo] = InspectorKind.allCases.map {
        CommandInfo(id: "view.inspector.\($0.rawValue)", title: "\($0.title) Inspector", menu: "View › Inspectors", defaultBinding: b("\($0.rawValue + 1)", [.command, .option]))
    }
}

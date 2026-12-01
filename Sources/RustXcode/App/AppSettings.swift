import SwiftUI

/// User preferences (Settings window), persisted in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    enum ThemeChoice: String, CaseIterable, Identifiable {
        case automatic = "Automatic", light = "Default (Light)", dark = "Default (Dark)"
        var id: String { rawValue }
    }

    private let defaults = UserDefaults.standard

    var fontSize: Double { didSet { defaults.set(fontSize, forKey: "fontSize"); notify() } }
    var lineHeight: Double { didSet { defaults.set(lineHeight, forKey: "lineHeight"); notify() } }
    var tabWidth: Int { didSet { defaults.set(tabWidth, forKey: "tabWidth"); notify() } }
    var indentWidth: Int { didSet { defaults.set(indentWidth, forKey: "indentWidth") } }
    var useSpaces: Bool { didSet { defaults.set(useSpaces, forKey: "useSpaces") } }
    var wrapLines: Bool { didSet { defaults.set(wrapLines, forKey: "wrapLines"); notify() } }
    var showLineNumbers: Bool { didSet { defaults.set(showLineNumbers, forKey: "showLineNumbers"); notify() } }
    var highlightCurrentLine: Bool { didSet { defaults.set(highlightCurrentLine, forKey: "highlightCurrentLine"); notify() } }
    var showPageGuide: Bool { didSet { defaults.set(showPageGuide, forKey: "showPageGuide"); notify() } }
    var pageGuideColumn: Int { didSet { defaults.set(pageGuideColumn, forKey: "pageGuideColumn"); notify() } }
    var autoCloseBrackets: Bool { didSet { defaults.set(autoCloseBrackets, forKey: "autoCloseBrackets") } }
    var trimTrailingWhitespace: Bool { didSet { defaults.set(trimTrailingWhitespace, forKey: "trimTrailingWhitespace") } }
    var suggestCompletionsWhileTyping: Bool { didSet { defaults.set(suggestCompletionsWhileTyping, forKey: "suggestCompletions") } }
    var showLiveIssues: Bool { didSet { defaults.set(showLiveIssues, forKey: "showLiveIssues"); notify() } }
    var showMinimap: Bool { didSet { defaults.set(showMinimap, forKey: "showMinimap"); notify() } }
    var showAuthors: Bool { didSet { defaults.set(showAuthors, forKey: "showAuthors"); notify() } }
    var showCodeCoverage: Bool { didSet { defaults.set(showCodeCoverage, forKey: "showCodeCoverage"); notify() } }
    var enableRustAnalyzer: Bool { didSet { defaults.set(enableRustAnalyzer, forKey: "enableRustAnalyzer") } }
    var checkCommand: String { didSet { defaults.set(checkCommand, forKey: "checkCommand") } }
    var showWelcomeAtLaunch: Bool { didSet { defaults.set(showWelcomeAtLaunch, forKey: "showWelcomeAtLaunch") } }
    var hideTargetFolder: Bool { didSet { defaults.set(hideTargetFolder, forKey: "hideTargetFolder") } }
    var cargoPath: String { didSet { defaults.set(cargoPath, forKey: "cargoPath") } }
    var rustAnalyzerPath: String { didSet { defaults.set(rustAnalyzerPath, forKey: "rustAnalyzerPath") } }
    var theme: ThemeChoice { didSet { defaults.set(theme.rawValue, forKey: "theme"); notify() } }
    var showDocumentationInCompletions: Bool { didSet { defaults.set(showDocumentationInCompletions, forKey: "completionDocs") } }

    private init() {
        defaults.register(defaults: [
            "fontSize": 13.0, "lineHeight": 1.1, "tabWidth": 4, "indentWidth": 4, "useSpaces": true,
            "wrapLines": true, "showLineNumbers": true, "highlightCurrentLine": true, "showPageGuide": false,
            "pageGuideColumn": 100, "autoCloseBrackets": true, "trimTrailingWhitespace": true,
            "suggestCompletions": true, "showLiveIssues": true, "showMinimap": true, "showAuthors": false, "showCodeCoverage": true, "enableRustAnalyzer": true,
            "checkCommand": "check", "showWelcomeAtLaunch": true, "hideTargetFolder": true, "cargoPath": "",
            "rustAnalyzerPath": "", "theme": ThemeChoice.automatic.rawValue, "completionDocs": true,
        ])
        fontSize = defaults.double(forKey: "fontSize")
        lineHeight = defaults.double(forKey: "lineHeight")
        tabWidth = defaults.integer(forKey: "tabWidth")
        indentWidth = defaults.integer(forKey: "indentWidth")
        useSpaces = defaults.bool(forKey: "useSpaces")
        wrapLines = defaults.bool(forKey: "wrapLines")
        showLineNumbers = defaults.bool(forKey: "showLineNumbers")
        highlightCurrentLine = defaults.bool(forKey: "highlightCurrentLine")
        showPageGuide = defaults.bool(forKey: "showPageGuide")
        pageGuideColumn = defaults.integer(forKey: "pageGuideColumn")
        autoCloseBrackets = defaults.bool(forKey: "autoCloseBrackets")
        trimTrailingWhitespace = defaults.bool(forKey: "trimTrailingWhitespace")
        suggestCompletionsWhileTyping = defaults.bool(forKey: "suggestCompletions")
        showLiveIssues = defaults.bool(forKey: "showLiveIssues")
        showMinimap = defaults.bool(forKey: "showMinimap")
        showAuthors = defaults.bool(forKey: "showAuthors")
        showCodeCoverage = defaults.bool(forKey: "showCodeCoverage")
        enableRustAnalyzer = defaults.bool(forKey: "enableRustAnalyzer")
        checkCommand = defaults.string(forKey: "checkCommand") ?? "check"
        showWelcomeAtLaunch = defaults.bool(forKey: "showWelcomeAtLaunch")
        hideTargetFolder = defaults.bool(forKey: "hideTargetFolder")
        cargoPath = defaults.string(forKey: "cargoPath") ?? ""
        rustAnalyzerPath = defaults.string(forKey: "rustAnalyzerPath") ?? ""
        theme = ThemeChoice(rawValue: defaults.string(forKey: "theme") ?? "") ?? .automatic
        showDocumentationInCompletions = defaults.bool(forKey: "completionDocs")
    }

    static let editorSettingsChanged = Notification.Name("RXEditorSettingsChanged")

    private func notify() {
        NotificationCenter.default.post(name: Self.editorSettingsChanged, object: nil)
    }

    var editorAppearance: NSAppearance? {
        switch theme {
        case .automatic: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    var resolvedCargo: String? {
        if !cargoPath.isEmpty, FileManager.default.isExecutableFile(atPath: cargoPath) { return cargoPath }
        return ShellEnvironment.which("cargo")
    }

    var resolvedRustAnalyzer: String? {
        if !rustAnalyzerPath.isEmpty, FileManager.default.isExecutableFile(atPath: rustAnalyzerPath) { return rustAnalyzerPath }
        return ShellEnvironment.which("rust-analyzer")
    }

    func increaseFontSize() { fontSize = min(36, fontSize + 1) }
    func decreaseFontSize() { fontSize = max(8, fontSize - 1) }
    func resetFontSize() { fontSize = 13 }
}

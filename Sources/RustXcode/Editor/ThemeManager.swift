import AppKit
import SwiftUI

/// Colors a source editor theme defines (Settings > Themes).
enum ThemeKey: String, CaseIterable, Codable, Identifiable {
    case background, text, currentLine, selection, insertionPoint, lineNumber, lineNumberCurrent
    case keyword, string, character, number, comment, docComment, mark, url, attribute, preprocessor
    case typeDeclaration, otherDeclaration, projectType, projectFunction, otherType, otherFunction

    var id: String { rawValue }

    var title: String {
        switch self {
        case .background: return "Background"
        case .text: return "Plain Text"
        case .currentLine: return "Current Line"
        case .selection: return "Selection"
        case .insertionPoint: return "Cursor"
        case .lineNumber: return "Line Numbers"
        case .lineNumberCurrent: return "Current Line Number"
        case .keyword: return "Keywords"
        case .string: return "Strings"
        case .character: return "Characters"
        case .number: return "Numbers"
        case .comment: return "Comments"
        case .docComment: return "Documentation Comments"
        case .mark: return "Marks"
        case .url: return "URLs"
        case .attribute: return "Attributes & Lifetimes"
        case .preprocessor: return "Macros"
        case .typeDeclaration: return "Declarations – Type"
        case .otherDeclaration: return "Declarations – Other"
        case .projectType: return "Project Type Names"
        case .projectFunction: return "Project Function, Constant & Field Names"
        case .otherType: return "Other Type Names"
        case .otherFunction: return "Other Function, Constant & Field Names"
        }
    }

    var isSyntax: Bool { ![.background, .text, .currentLine, .selection, .insertionPoint, .lineNumber, .lineNumberCurrent].contains(self) }
}

struct ThemeDefinition: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var isDark: Bool
    var builtIn: Bool
    /// ThemeKey raw value → "RRGGBB" or "RRGGBBAA".
    var colors: [String: String]

    func color(_ key: ThemeKey) -> NSColor {
        if let hex = colors[key.rawValue], let c = NSColor(hexString: hex) { return c }
        return (isDark ? ThemeLibrary.defaultDark : ThemeLibrary.defaultLight).colors[key.rawValue].flatMap { NSColor(hexString: $0) } ?? .labelColor
    }
}

extension NSColor {
    convenience init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let hasAlpha = s.count == 8
        let r = CGFloat((v >> (hasAlpha ? 24 : 16)) & 0xFF) / 255
        let g = CGFloat((v >> (hasAlpha ? 16 : 8)) & 0xFF) / 255
        let b = CGFloat((v >> (hasAlpha ? 8 : 0)) & 0xFF) / 255
        let a = hasAlpha ? CGFloat(v & 0xFF) / 255 : 1
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded()), b = Int((c.blueComponent * 255).rounded())
        let a = Int((c.alphaComponent * 255).rounded())
        return a == 255 ? String(format: "%02X%02X%02X", r, g, b) : String(format: "%02X%02X%02X%02X", r, g, b, a)
    }
}

enum ThemeLibrary {
    private static func theme(_ name: String, dark: Bool, _ colors: [ThemeKey: String]) -> ThemeDefinition {
        ThemeDefinition(id: name, name: name, isDark: dark, builtIn: true,
                        colors: Dictionary(uniqueKeysWithValues: colors.map { ($0.key.rawValue, $0.value) }))
    }

    static let defaultLight = theme("Default (Light)", dark: false, [
        .background: "FFFFFF", .text: "000000D9", .currentLine: "E8F2FF", .selection: "A4CDFF", .insertionPoint: "000000",
        .lineNumber: "A6A6A6", .lineNumberCurrent: "000000D9", .keyword: "9B2393", .string: "C41A16", .character: "1C00CF",
        .number: "1C00CF", .comment: "5D6C79", .docComment: "5D6C79", .mark: "4A5560", .url: "0E0EFF", .attribute: "815F03",
        .preprocessor: "643820", .typeDeclaration: "0B4F79", .otherDeclaration: "0F68A0", .projectType: "1C464A",
        .projectFunction: "326D74", .otherType: "3900A0", .otherFunction: "6C36A9",
    ])

    static let defaultDark = theme("Default (Dark)", dark: true, [
        .background: "1F1F24", .text: "FFFFFFD9", .currentLine: "23252B", .selection: "515B70", .insertionPoint: "FFFFFF",
        .lineNumber: "747478", .lineNumberCurrent: "FFFFFFE6", .keyword: "FC5FA3", .string: "FC6A5D", .character: "D0BF69",
        .number: "D0BF69", .comment: "6C7986", .docComment: "6C7986", .mark: "92A1B1", .url: "5482FF", .attribute: "BF8555",
        .preprocessor: "FD8F3F", .typeDeclaration: "5DD8FF", .otherDeclaration: "41A1C0", .projectType: "9EF1DD",
        .projectFunction: "67B7A4", .otherType: "D0A8FF", .otherFunction: "A167E6",
    ])

    static let builtIns: [ThemeDefinition] = [
        defaultLight,
        defaultDark,
        theme("High Contrast (Light)", dark: false, [
            .background: "FFFFFF", .text: "000000", .currentLine: "E3EEFF", .selection: "9CC6FF", .insertionPoint: "000000",
            .lineNumber: "7A7A7A", .lineNumberCurrent: "000000", .keyword: "7A0F73", .string: "A40E0B", .character: "0E0099",
            .number: "0E0099", .comment: "3F4A55", .docComment: "3F4A55", .mark: "2B333B", .url: "0000CC", .attribute: "5E4500",
            .preprocessor: "4A2810", .typeDeclaration: "053A5C", .otherDeclaration: "08507E", .projectType: "0F3336",
            .projectFunction: "1F5257", .otherType: "2A0080", .otherFunction: "4F2385",
        ]),
        theme("High Contrast (Dark)", dark: true, [
            .background: "000000", .text: "FFFFFF", .currentLine: "1A1A1A", .selection: "3D4A66", .insertionPoint: "FFFFFF",
            .lineNumber: "9A9A9A", .lineNumberCurrent: "FFFFFF", .keyword: "FF66B3", .string: "FF7A6B", .character: "FFE066",
            .number: "FFE066", .comment: "8FA3B8", .docComment: "8FA3B8", .mark: "B9C7D6", .url: "6E9BFF", .attribute: "E0A066",
            .preprocessor: "FFA347", .typeDeclaration: "66E0FF", .otherDeclaration: "4FC3E8", .projectType: "B8FFEB",
            .projectFunction: "7FE0C8", .otherType: "E0BFFF", .otherFunction: "C08AFF",
        ]),
        theme("Midnight", dark: true, [
            .background: "0B0D12", .text: "E6E6E6", .currentLine: "161A22", .selection: "2F3B52", .insertionPoint: "FFFFFF",
            .lineNumber: "5A5F6B", .lineNumberCurrent: "DADADA", .keyword: "D35FD4", .string: "E8645A", .character: "8B87FF",
            .number: "8B87FF", .comment: "4F8A3C", .docComment: "5E9A4A", .mark: "7FBF6A", .url: "4C8DFF", .attribute: "C9A26B",
            .preprocessor: "D89A4A", .typeDeclaration: "4FD1E8", .otherDeclaration: "4FB0C9", .projectType: "7FE3CE",
            .projectFunction: "5FBFA8", .otherType: "9C8CFF", .otherFunction: "8A7BE8",
        ]),
        theme("Dusk", dark: true, [
            .background: "1E1A2B", .text: "EDE7F6", .currentLine: "27223A", .selection: "45405E", .insertionPoint: "F5E0DC",
            .lineNumber: "6C6383", .lineNumberCurrent: "EDE7F6", .keyword: "C4A2F2", .string: "F48FA0", .character: "F2D98C",
            .number: "F5A97F", .comment: "7E7491", .docComment: "8A7FA0", .mark: "A99BC2", .url: "8AB0F5", .attribute: "EFB8DD",
            .preprocessor: "F5A97F", .typeDeclaration: "86D5E6", .otherDeclaration: "6FBFE3", .projectType: "8FD9CC",
            .projectFunction: "9FD99A", .otherType: "AEB7F7", .otherFunction: "85ABF2",
        ]),
        theme("Sunset", dark: false, [
            .background: "FFFCF5", .text: "3A2E26", .currentLine: "FBF1DE", .selection: "F5D9A8", .insertionPoint: "3A2E26",
            .lineNumber: "C2B5A6", .lineNumberCurrent: "3A2E26", .keyword: "B4235E", .string: "C2410C", .character: "9333EA",
            .number: "9333EA", .comment: "A08C78", .docComment: "9A846E", .mark: "6E5A48", .url: "1D4ED8", .attribute: "A16207",
            .preprocessor: "92400E", .typeDeclaration: "0F766E", .otherDeclaration: "0E7490", .projectType: "115E59",
            .projectFunction: "0F766E", .otherType: "7C3AED", .otherFunction: "6D28D9",
        ]),
    ]
}

/// Thread-safe snapshot of the active light/dark theme colors, read by dynamic NSColors at draw time.
enum ThemeSnapshot {
    nonisolated(unsafe) private static var light: [ThemeKey: NSColor] = colors(ThemeLibrary.defaultLight)
    nonisolated(unsafe) private static var dark: [ThemeKey: NSColor] = colors(ThemeLibrary.defaultDark)
    private static let lock = NSLock()

    static func colors(_ theme: ThemeDefinition) -> [ThemeKey: NSColor] {
        Dictionary(uniqueKeysWithValues: ThemeKey.allCases.map { ($0, theme.color($0)) })
    }

    static func set(light l: ThemeDefinition, dark d: ThemeDefinition) {
        let lc = colors(l), dc = colors(d)
        lock.lock(); light = lc; dark = dc; lock.unlock()
    }

    static func color(_ key: ThemeKey, dark isDark: Bool) -> NSColor {
        lock.lock(); defer { lock.unlock() }
        return (isDark ? dark : light)[key] ?? .labelColor
    }

    /// A dynamic color that follows the theme chosen for the current appearance.
    static func dynamic(_ key: ThemeKey) -> NSColor {
        NSColor(name: NSColor.Name("rx.theme.\(key.rawValue)")) { appearance in
            color(key, dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        }
    }
}

@MainActor
@Observable
final class ThemeManager {
    static let shared = ThemeManager()
    private let defaults = UserDefaults.standard

    private(set) var customThemes: [ThemeDefinition] = []
    var lightThemeID: String { didSet { defaults.set(lightThemeID, forKey: "lightThemeID"); apply() } }
    var darkThemeID: String { didSet { defaults.set(darkThemeID, forKey: "darkThemeID"); apply() } }

    var allThemes: [ThemeDefinition] { ThemeLibrary.builtIns + customThemes }

    private init() {
        lightThemeID = defaults.string(forKey: "lightThemeID") ?? ThemeLibrary.defaultLight.id
        darkThemeID = defaults.string(forKey: "darkThemeID") ?? ThemeLibrary.defaultDark.id
        if let data = defaults.data(forKey: "customThemes"), let list = try? JSONDecoder().decode([ThemeDefinition].self, from: data) {
            customThemes = list
        }
        apply(notify: false)
    }

    func theme(_ id: String) -> ThemeDefinition? { allThemes.first { $0.id == id } }

    var lightTheme: ThemeDefinition { theme(lightThemeID) ?? ThemeLibrary.defaultLight }
    var darkTheme: ThemeDefinition { theme(darkThemeID) ?? ThemeLibrary.defaultDark }

    @discardableResult
    func duplicate(_ source: ThemeDefinition) -> ThemeDefinition {
        var name = "\(source.name) Copy"
        var n = 2
        while allThemes.contains(where: { $0.name == name }) { name = "\(source.name) Copy \(n)"; n += 1 }
        var copy = source
        copy.id = UUID().uuidString
        copy.name = name
        copy.builtIn = false
        customThemes.append(copy)
        save()
        return copy
    }

    func delete(_ id: String) {
        customThemes.removeAll { $0.id == id }
        if lightThemeID == id { lightThemeID = ThemeLibrary.defaultLight.id }
        if darkThemeID == id { darkThemeID = ThemeLibrary.defaultDark.id }
        save()
    }

    func update(_ id: String, _ change: (inout ThemeDefinition) -> Void) {
        guard let idx = customThemes.firstIndex(where: { $0.id == id }) else { return }
        change(&customThemes[idx])
        save()
    }

    func setColor(_ id: String, _ key: ThemeKey, _ color: NSColor) {
        update(id) { $0.colors[key.rawValue] = color.hexString }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(customThemes) { defaults.set(data, forKey: "customThemes") }
        apply()
    }

    private func apply(notify: Bool = true) {
        ThemeSnapshot.set(light: lightTheme, dark: darkTheme)
        if notify { NotificationCenter.default.post(name: AppSettings.editorSettingsChanged, object: nil) }
    }
}

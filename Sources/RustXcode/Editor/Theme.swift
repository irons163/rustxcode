import AppKit
import SwiftUI

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }

    /// A color that resolves differently in Aqua and Dark Aqua, like Xcode's default themes.
    static func dynamic(_ light: NSColor, _ dark: NSColor, name: String) -> NSColor {
        NSColor(name: NSColor.Name(name)) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1, name: String) -> NSColor {
        dynamic(NSColor(hex: light, alpha: lightAlpha), NSColor(hex: dark, alpha: darkAlpha), name: name)
    }
}

/// Editor colors. Syntax and editor colors follow the themes chosen in Settings > Themes
/// (Xcode's "Default (Light)" / "Default (Dark)" by default); status colors are fixed.
enum EditorTheme {
    static let background = ThemeSnapshot.dynamic(.background)
    static let text = ThemeSnapshot.dynamic(.text)
    static let comment = ThemeSnapshot.dynamic(.comment)
    static let docComment = ThemeSnapshot.dynamic(.docComment)
    static let mark = ThemeSnapshot.dynamic(.mark)
    static let string = ThemeSnapshot.dynamic(.string)
    static let character = ThemeSnapshot.dynamic(.character)
    static let number = ThemeSnapshot.dynamic(.number)
    static let keyword = ThemeSnapshot.dynamic(.keyword)
    static let preprocessor = ThemeSnapshot.dynamic(.preprocessor)
    static let url = ThemeSnapshot.dynamic(.url)
    static let attribute = ThemeSnapshot.dynamic(.attribute)
    static let typeDeclaration = ThemeSnapshot.dynamic(.typeDeclaration)
    static let otherDeclaration = ThemeSnapshot.dynamic(.otherDeclaration)
    static let projectType = ThemeSnapshot.dynamic(.projectType)
    static let projectFunction = ThemeSnapshot.dynamic(.projectFunction)
    static let otherType = ThemeSnapshot.dynamic(.otherType)
    static let otherFunction = ThemeSnapshot.dynamic(.otherFunction)
    static let heading = ThemeSnapshot.dynamic(.text)

    static let currentLine = ThemeSnapshot.dynamic(.currentLine)
    static let selection = ThemeSnapshot.dynamic(.selection)
    static let insertionPoint = ThemeSnapshot.dynamic(.insertionPoint)
    static let lineNumber = ThemeSnapshot.dynamic(.lineNumber)
    static let lineNumberCurrent = ThemeSnapshot.dynamic(.lineNumberCurrent)
    static let placeholderFill = NSColor.dynamic(light: 0xD2DCEA, dark: 0x3D4757, name: "rx.placeholder")
    static let placeholderSelectedFill = NSColor.dynamic(light: 0x7FAEF5, dark: 0x3F6FC5, name: "rx.placeholderSel")
    static let foldCapsule = NSColor.dynamic(light: 0xF2E7B8, dark: 0x5B5338, name: "rx.foldCapsule")
    static let foldCapsuleText = NSColor.dynamic(light: 0x6E5E1C, dark: 0xE8DCA8, name: "rx.foldCapsuleText")
    static let foldRibbon = NSColor.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.10, darkAlpha: 0.13, name: "rx.foldRibbon")
    static let foldHighlight = NSColor.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.035, darkAlpha: 0.045, name: "rx.foldHighlight")
    static let pageGuide = NSColor.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.04, darkAlpha: 0.04, name: "rx.pageGuide")

    static let uncoveredLine = NSColor.dynamic(light: 0xFF3B30, dark: 0xFF453A, lightAlpha: 0.06, darkAlpha: 0.09, name: "rx.uncovered")
    static let errorLine = NSColor.dynamic(light: 0xFF3B30, dark: 0xFF453A, lightAlpha: 0.12, darkAlpha: 0.16, name: "rx.errorLine")
    static let warningLine = NSColor.dynamic(light: 0xFFCC00, dark: 0xFFD60A, lightAlpha: 0.16, darkAlpha: 0.12, name: "rx.warningLine")
    static let errorBanner = NSColor.dynamic(light: 0xF8D7D5, dark: 0x5A2A2B, name: "rx.errorBanner")
    static let warningBanner = NSColor.dynamic(light: 0xFBEFC5, dark: 0x51472A, name: "rx.warningBanner")
    static let debugLine = NSColor.dynamic(light: 0x34C759, dark: 0x30D158, lightAlpha: 0.18, darkAlpha: 0.22, name: "rx.debugLine")
    static let debugBanner = NSColor.dynamic(light: 0xCDEFD3, dark: 0x234A2C, name: "rx.debugBanner")
    static let breakpoint = NSColor(hex: 0x3B7CF5)
    static let breakpointDisabled = NSColor(hex: 0x3B7CF5, alpha: 0.35)
    static let changeBar = NSColor.dynamic(light: 0x3B7CF5, dark: 0x4A8BFF, name: "rx.change")

    @MainActor static var fontSize: CGFloat { CGFloat(AppSettings.shared.fontSize) }
    @MainActor static func font(size: CGFloat? = nil, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size ?? fontSize, weight: weight)
    }

    static func color(for kind: TokenKind) -> NSColor {
        switch kind {
        case .plain, .identifier, .punctuation: return text
        case .keyword: return keyword
        case .string: return string
        case .character: return character
        case .number: return number
        case .comment: return comment
        case .docComment: return docComment
        case .mark: return mark
        case .url: return url
        case .attribute, .lifetime: return attribute
        case .macro: return preprocessor
        case .typeDeclaration: return typeDeclaration
        case .otherDeclaration: return otherDeclaration
        case .projectType: return projectType
        case .projectFunction, .projectConstant, .projectVariable: return projectFunction
        case .otherType: return otherType
        case .otherFunction, .otherConstant, .otherVariable: return otherFunction
        case .placeholder: return text
        case .heading: return heading
        }
    }

    static func isBold(_ kind: TokenKind) -> Bool {
        kind == .keyword || kind == .mark || kind == .heading
    }
}

extension Color {
    static let xcodeError = Color(nsColor: NSColor(hex: 0xFF3B30))
    static let xcodeWarning = Color(nsColor: NSColor(hex: 0xF5B400))
    static let xcodeRust = Color(nsColor: NSColor(hex: 0xDE6A2A))
    static let xcodeFolder = Color(nsColor: NSColor(hex: 0x3D8BF2))
}

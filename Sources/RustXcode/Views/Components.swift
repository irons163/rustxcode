import SwiftUI
import AppKit

/// Xcode-like file type icons.
struct FileIcon: View {
    let url: URL
    var isDirectory: Bool = false
    var isRoot: Bool = false
    var size: CGFloat = 14

    var body: some View {
        let (name, color) = Self.symbol(for: url, isDirectory: isDirectory, isRoot: isRoot)
        Image(systemName: name)
            .font(.system(size: size * 0.92, weight: .regular))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(color)
            .frame(width: size + 4, height: size)
    }

    static func symbol(for url: URL, isDirectory: Bool, isRoot: Bool = false) -> (String, Color) {
        if isRoot { return ("shippingbox.fill", .xcodeFolder) }
        if isDirectory {
            switch url.lastPathComponent {
            case "src": return ("folder.fill", .xcodeFolder)
            case "tests": return ("checkmark.diamond.fill", .xcodeFolder)
            case "target": return ("folder.fill", .gray)
            default: return ("folder.fill", .xcodeFolder)
            }
        }
        let name = url.lastPathComponent
        switch name {
        case "Cargo.toml": return ("shippingbox", .xcodeRust)
        case "Cargo.lock": return ("lock.fill", .gray)
        case "build.rs": return ("hammer.fill", .xcodeRust)
        case ".gitignore", ".gitattributes": return ("eye.slash", .gray)
        case "LICENSE", "LICENSE-MIT", "LICENSE-APACHE", "COPYING": return ("doc.plaintext", .gray)
        case "rust-toolchain", "rust-toolchain.toml", "rustfmt.toml", ".rustfmt.toml", "clippy.toml": return ("wrench.and.screwdriver.fill", .gray)
        default: break
        }
        switch url.pathExtension.lowercased() {
        case "rs": return ("r.square.fill", .xcodeRust)
        case "toml": return ("gearshape.fill", .gray)
        case "md", "markdown": return ("doc.richtext.fill", Color(nsColor: NSColor(hex: 0x4A7DCF)))
        case "json", "yaml", "yml", "ron": return ("curlybraces.square.fill", .gray)
        case "png", "jpg", "jpeg", "gif", "svg", "ico", "icns": return ("photo.fill", Color(nsColor: NSColor(hex: 0x3FA79B)))
        case "sh", "zsh", "bash": return ("terminal.fill", .gray)
        case "c", "h", "cpp", "hpp", "cc": return ("c.square.fill", Color(nsColor: NSColor(hex: 0x6C7BD1)))
        case "wgsl", "glsl", "metal": return ("cube.fill", Color(nsColor: NSColor(hex: 0x8E6CC9)))
        case "txt": return ("doc.text.fill", .gray)
        default: return ("doc.fill", .gray)
        }
    }
}

/// Colored square letter badge used for symbols (S, E, f, M…).
struct SymbolBadge: View {
    let letter: String
    let color: Color
    var size: CGFloat = 15

    var body: some View {
        Text(letter)
            .font(.system(size: letter.count > 1 ? size * 0.5 : size * 0.68, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.22).fill(color))
    }
}

extension OutlineSymbol.Kind {
    var badge: SymbolBadge { SymbolBadge(letter: badgeLetter, color: badgeColor) }
}

/// Gives SwiftUI views access to their hosting NSWindow.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = AccessorView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class AccessorView: NSView {
        var onWindow: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}

/// Bottom-of-navigator filter field, Xcode style.
struct NavigatorFilterField: View {
    @Binding var text: String
    var prompt: String = "Filter"

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundStyle(text.isEmpty ? .secondary : Color.accentColor)
                .font(.system(size: 12))
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .iconHelp("Clear Filter")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.6)))
    }
}

/// Simple markdown renderer for Quick Help (headings, paragraphs, code fences).
struct MarkdownView: View {
    let markdown: String
    var codeFontSize: CGFloat = 12

    private enum Block: Hashable {
        case code(String, String)
        case heading(String)
        case paragraph(String)
        case rule
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        var code: [String] = []
        var lang = ""
        var inFence = false
        func flushParagraph() {
            if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
        }
        for line in markdown.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inFence {
                    result.append(.code(lang, code.joined(separator: "\n")))
                    code = []
                    inFence = false
                } else {
                    flushParagraph()
                    lang = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "```", with: "")
                    inFence = true
                }
                continue
            }
            if inFence { code.append(line); continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "***" { flushParagraph(); result.append(.rule); continue }
            if trimmed.hasPrefix("#") {
                flushParagraph()
                result.append(.heading(trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
                continue
            }
            if trimmed.isEmpty { flushParagraph(); continue }
            paragraph.append(line)
        }
        if inFence { result.append(.code(lang, code.joined(separator: "\n"))) }
        flushParagraph()
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .code(let lang, let code):
                    Text(Self.highlight(code, language: lang.isEmpty || lang == "rust" ? .rust : .plain, size: codeFontSize))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .heading(let text):
                    Text(text).font(.headline)
                case .paragraph(let text):
                    Text(Self.inline(text))
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .rule:
                    Divider()
                }
            }
        }
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    @MainActor
    static func highlight(_ code: String, language: SourceLanguage, size: CGFloat) -> AttributedString {
        let ns = code as NSString
        let attr = NSMutableAttributedString(string: code, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
            .foregroundColor: EditorTheme.text,
        ])
        for t in Lexer.tokenize(ns, language: language) where t.kind != .identifier && t.kind != .punctuation && t.kind != .plain {
            attr.addAttribute(.foregroundColor, value: EditorTheme.color(for: t.kind), range: t.range)
            if EditorTheme.isBold(t.kind) {
                attr.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: size, weight: .bold), range: t.range)
            }
        }
        return (try? AttributedString(attr, including: \.appKit)) ?? AttributedString(code)
    }
}

/// Small rounded count capsule (issue counts etc.).
struct CountBadge: View {
    let count: Int
    var body: some View {
        Text("\(count)")
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
    }
}

struct EmptyStateView: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(spacing: 4) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            if let subtitle { Text(subtitle).font(.system(size: 11)).foregroundStyle(.tertiary).multilineTextAlignment(.center) }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// Tooltip for an icon-only control that VoiceOver also reads, without the shortcut in parentheses.
    /// (Without a label it reads the SF Symbol's name, such as "Forward" for Step Over.)
    func iconHelp(_ text: String) -> some View {
        help(Text(verbatim: text)).accessibilityLabel(Text(verbatim: iconLabel(from: text)))
    }
}

func iconLabel(from help: String) -> String {
    guard let range = help.range(of: " (") else { return help }
    return String(help[..<range.lowerBound])
}

import Foundation
import SwiftUI

struct TextEdit: Hashable {
    var fileURL: URL
    var startLine: Int      // 0-based
    var startColumn: Int    // 0-based UTF-16
    var endLine: Int
    var endColumn: Int
    var newText: String
    /// The complete lines the compiler saw here; the edit's columns only make sense for them.
    var expectedLines: [String]?
}

struct FixIt: Hashable, Identifiable {
    var id = UUID()
    var title: String
    var edits: [TextEdit]
}

/// A compiler / analyzer / test diagnostic, shown in the Issue navigator and inline.
struct Issue: Identifiable, Hashable {
    enum Severity: Int, Comparable {
        case note = 0, warning = 1, error = 2
        static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }

        var symbol: String {
            switch self {
            case .error: return "xmark.octagon.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .note: return "info.circle.fill"
            }
        }
        var color: Color {
            switch self {
            case .error: return .xcodeError
            case .warning: return .xcodeWarning
            case .note: return .secondary
            }
        }
    }

    enum Source: String { case build = "Buildtime", live = "Live", test = "Test", analyze = "Analyzer" }

    var id = UUID()
    var severity: Severity
    var message: String
    var fileURL: URL?
    var line: Int = 0
    var column: Int = 0
    var endLine: Int = 0
    var endColumn: Int = 0
    var code: String?
    var source: Source
    var notes: [String] = []
    var fixIts: [FixIt] = []
    var rendered: String?

    /// Identity used to merge the same diagnostic reported by cargo and by rust-analyzer.
    var locationKey: String {
        let headline = message.components(separatedBy: "\n").first ?? message
        return "\(fileURL?.path ?? "")#\(line)#\(code ?? headline)"
    }

    var locationDescription: String {
        guard let fileURL else { return "" }
        return "\(fileURL.lastPathComponent):\(line + 1):\(column + 1)"
    }
}

extension Issue {
    /// Convert a rustc JSON diagnostic (from `cargo --message-format=json`) into issues.
    static func fromRustc(_ diag: RustcDiagnostic, workspaceRoot: URL, source: Source = .build) -> Issue? {
        // rustc's summaries ("aborting due to…", "For more information…", "N warnings emitted")
        // aren't issues; Xcode doesn't list them either.
        if diag.level == "failure-note" { return nil }
        if diag.spans.isEmpty, diag.message.hasPrefix("aborting due to") || diag.message.contains("warning emitted")
            || diag.message.contains("warnings emitted") || diag.message.hasPrefix("For more information") { return nil }
        let severity: Severity
        switch diag.level {
        case "error", "error: internal compiler error": severity = .error
        case "warning": severity = .warning
        case "note", "help", "failure-note": severity = .note
        default: severity = .warning
        }
        var issue = Issue(severity: severity, message: diag.message, source: source)
        issue.code = diag.code?.code
        issue.rendered = diag.rendered

        func resolve(_ span: RustcDiagnostic.Span) -> (URL, Int, Int, Int, Int, [String])? {
            var s = span
            // Follow macro expansions back to user code.
            while !s.file_name.hasSuffix(".rs") || s.file_name.hasPrefix("<"), let e = s.expansionSpan { s = e }
            let path = s.file_name.hasPrefix("/") ? URL(fileURLWithPath: s.file_name) : workspaceRoot.appendingPathComponent(s.file_name)
            guard FileManager.default.fileExists(atPath: path.path) else { return nil }
            let lineText = s.text.first?.text ?? ""
            let startCol = utf16Column(lineText, charColumn: s.column_start - 1)
            let endLineText = s.text.last?.text ?? lineText
            let endCol = utf16Column(endLineText, charColumn: s.column_end - 1)
            return (path.canonical, s.line_start - 1, startCol, s.line_end - 1, endCol, s.text.map(\.text))
        }

        if let primary = diag.spans.first(where: { $0.is_primary }) ?? diag.spans.first, let loc = resolve(primary) {
            (issue.fileURL, issue.line, issue.column, issue.endLine, issue.endColumn) = (loc.0, loc.1, loc.2, loc.3, loc.4)
            if let label = primary.label, !label.isEmpty, label != diag.message {
                issue.notes.append(label)
            }
        } else if diag.spans.isEmpty == false {
            return nil
        }

        for child in diag.children {
            var noteText = "\(child.level): \(child.message)"
            let suggestions = child.spans.filter { $0.suggested_replacement != nil }
            if !suggestions.isEmpty {
                var edits: [TextEdit] = []
                for sp in suggestions {
                    guard let (url, l, c, el, ec, lines) = resolve(sp), let rep = sp.suggested_replacement else { continue }
                    edits.append(TextEdit(fileURL: url, startLine: l, startColumn: c, endLine: el, endColumn: ec, newText: rep, expectedLines: lines))
                }
                // Half a suggestion is worse than none.
                if !edits.isEmpty, edits.count == suggestions.count {
                    let first = suggestions.first?.suggested_replacement ?? ""
                    let title: String
                    if child.message.contains("`") || first.isEmpty || first.contains("\n") {
                        title = child.message.prefix(1).uppercased() + child.message.dropFirst()
                    } else {
                        title = "\(child.message.prefix(1).uppercased() + child.message.dropFirst()): '\(first)'"
                    }
                    issue.fixIts.append(FixIt(title: title, edits: edits))
                    if let rep = suggestions.first?.suggested_replacement, !rep.isEmpty, !rep.contains("\n") {
                        noteText += ": `\(rep)`"
                    }
                }
            }
            issue.notes.append(noteText)
        }
        return issue
    }

    static func utf16Column(_ line: String, charColumn: Int) -> Int {
        guard charColumn > 0 else { return 0 }
        var count = 0
        var utf16 = 0
        for scalar in line.unicodeScalars {
            if count == charColumn { break }
            utf16 += scalar.utf16.count
            count += 1
        }
        if count < charColumn { utf16 += charColumn - count }
        return utf16
    }
}

// MARK: - rustc / cargo JSON messages

struct RustcDiagnostic: Decodable {
    struct Code: Decodable { var code: String }
    struct Span: Decodable {
        struct Text: Decodable { var text: String }
        struct Expansion: Decodable { var span: Span }
        var file_name: String
        var line_start: Int
        var line_end: Int
        var column_start: Int
        var column_end: Int
        var is_primary: Bool
        var text: [Text]
        var label: String?
        var suggested_replacement: String?
        var expansion: Box<Expansion>?

        enum CodingKeys: String, CodingKey {
            case file_name, line_start, line_end, column_start, column_end, is_primary, text, label, suggested_replacement, expansion
        }
    }
    var message: String
    var code: Code?
    var level: String
    var spans: [Span]
    var children: [RustcDiagnostic]
    var rendered: String?
}

/// Indirection so recursive Decodable structs are allowed.
final class Box<T: Decodable>: Decodable {
    let value: T
    init(from decoder: Decoder) throws { value = try T(from: decoder) }
}

extension RustcDiagnostic.Span {
    var expansionSpan: RustcDiagnostic.Span? { expansion?.value.span }
}

struct CargoMessage: Decodable {
    struct Target: Decodable {
        var name: String
        var kind: [String]
        var src_path: String
    }
    struct Profile: Decodable { var test: Bool? }
    var reason: String
    var package_id: String?
    var target: Target?
    var message: RustcDiagnostic?
    var executable: String?
    var fresh: Bool?
    var success: Bool?
    var profile: Profile?
    var filenames: [String]?
}

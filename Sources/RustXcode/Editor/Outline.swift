import Foundation
import SwiftUI

/// A structural item in a source file (jump bar, Symbol navigator, tests).
struct OutlineSymbol: Identifiable, Hashable {
    enum Kind: String, Hashable {
        case function, method, structType, enumType, traitType, typeAlias, unionType
        case impl, module, constant, staticVar, macro, mark, field, variant

        var badgeLetter: String {
            switch self {
            case .function: return "f"
            case .method: return "M"
            case .structType: return "S"
            case .enumType: return "E"
            case .traitType: return "Tr"
            case .typeAlias: return "T"
            case .unionType: return "U"
            case .impl: return "Im"
            case .module: return "{}"
            case .constant: return "K"
            case .staticVar: return "V"
            case .macro: return "#"
            case .mark: return "—"
            case .field: return "P"
            case .variant: return "C"
            }
        }

        var badgeColor: Color {
            switch self {
            case .function, .method: return Color(nsColor: NSColor(hex: 0x3B7CF5))
            case .structType, .enumType, .unionType, .typeAlias: return Color(nsColor: NSColor(hex: 0xA25BD9))
            case .traitType: return Color(nsColor: NSColor(hex: 0xC2539B))
            case .impl: return Color(nsColor: NSColor(hex: 0xE8892E))
            case .module: return Color(nsColor: NSColor(hex: 0x7C8590))
            case .constant, .staticVar, .field, .variant: return Color(nsColor: NSColor(hex: 0x3FA79B))
            case .macro: return Color(nsColor: NSColor(hex: 0xD46A3A))
            case .mark: return .secondary
            }
        }

        var isType: Bool { [.structType, .enumType, .traitType, .typeAlias, .unionType].contains(self) }
    }

    var id: String
    var name: String
    var kind: Kind
    var range: NSRange
    var nameRange: NSRange
    var children: [OutlineSymbol] = []
    var isTest: Bool = false
    var modulePath: [String] = []

    var optionalChildren: [OutlineSymbol]? { children.isEmpty ? nil : children }

    func flattened() -> [OutlineSymbol] {
        [self] + children.flatMap { $0.flattened() }
    }
}

enum RustOutline {
    static func parse(tokens: [Token], text: NSString) -> [OutlineSymbol] {
        var parser = Parser(tokens: tokens.filter { !($0.kind == .comment || $0.kind == .docComment || $0.kind == .url) }, text: text)
        return parser.parseItems(container: nil, modulePath: [])
    }

    private struct Parser {
        let tokens: [Token]
        let text: NSString
        var i = 0

        init(tokens: [Token], text: NSString) {
            self.tokens = tokens
            self.text = text
        }

        func word(_ t: Token) -> String { text.substring(with: t.range) }

        func isPunct(_ t: Token, _ ch: UInt16) -> Bool {
            t.kind == .punctuation && t.length == 1 && text.character(at: t.location) == ch
        }

        /// Index of the matching close token for an open bracket at `open`.
        func matching(_ open: Int) -> Int {
            var depth = 0
            var k = open
            while k < tokens.count {
                let t = tokens[k]
                if t.kind == .punctuation && t.length == 1 {
                    let ch = text.character(at: t.location)
                    if ch == 123 || ch == 40 || ch == 91 { depth += 1 }
                    else if ch == 125 || ch == 41 || ch == 93 {
                        depth -= 1
                        if depth == 0 { return k }
                    }
                }
                k += 1
            }
            return tokens.count - 1
        }

        /// From `start`, find the first `{` or `;` at bracket depth zero.
        func bodyOrTerminator(from start: Int) -> (index: Int, isBody: Bool)? {
            var depth = 0
            var k = start
            while k < tokens.count {
                let t = tokens[k]
                if t.kind == .punctuation && t.length == 1 {
                    let ch = text.character(at: t.location)
                    if ch == 40 || ch == 91 { depth += 1 }
                    else if ch == 41 || ch == 93 { depth -= 1 }
                    else if depth <= 0 && ch == 123 { return (k, true) }
                    else if depth <= 0 && ch == 59 { return (k, false) }
                    else if ch == 125 && depth <= 0 { return nil }
                }
                k += 1
            }
            return nil
        }

        mutating func parseItems(container: OutlineSymbol.Kind?, modulePath: [String]) -> [OutlineSymbol] {
            var items: [OutlineSymbol] = []
            var attrs: [String] = []
            var itemStart: Int? = nil

            func makeID(_ name: String, _ kind: OutlineSymbol.Kind, _ loc: Int) -> String {
                (modulePath + [name]).joined(separator: "::") + "#\(kind.rawValue)@\(loc)"
            }

            while i < tokens.count {
                let t = tokens[i]
                if t.kind == .mark {
                    var title = word(t)
                    title = String(title.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if title.hasPrefix("-") { title = String(title.dropFirst()).trimmingCharacters(in: .whitespaces) }
                    if !title.isEmpty {
                        items.append(OutlineSymbol(id: "mark@\(t.location)", name: title, kind: .mark, range: t.range, nameRange: t.range))
                    }
                    i += 1
                    continue
                }
                if t.kind == .attribute {
                    attrs.append(word(t).replacingOccurrences(of: " ", with: ""))
                    if itemStart == nil { itemStart = t.location }
                    i += 1
                    continue
                }
                if isPunct(t, 125) { return items } // }
                if isPunct(t, 123) { i = matching(i) + 1; attrs = []; itemStart = nil; continue }

                if t.kind == .macro && word(t).hasPrefix("macro_rules") {
                    let start = itemStart ?? t.location
                    if i + 1 < tokens.count, tokens[i + 1].isIdentifier {
                        let nameTok = tokens[i + 1]
                        var end = nameTok.end
                        if i + 2 < tokens.count {
                            let close = matching(i + 2)
                            end = tokens[close].end
                            i = close + 1
                        } else { i += 2 }
                        let name = word(nameTok) + "!"
                        items.append(OutlineSymbol(id: makeID(name, .macro, start), name: name, kind: .macro,
                                                   range: NSRange(location: start, length: end - start),
                                                   nameRange: nameTok.range, modulePath: modulePath))
                    } else { i += 1 }
                    attrs = []; itemStart = nil
                    continue
                }

                guard t.kind == .keyword else {
                    attrs = []; itemStart = nil
                    i += 1
                    continue
                }
                let w = word(t)
                switch w {
                case "pub", "unsafe", "async", "extern", "default", "crate", "in", "super", "self":
                    if itemStart == nil { itemStart = t.location }
                    // Skip visibility restrictions like pub(crate)
                    if w == "pub", i + 1 < tokens.count, isPunct(tokens[i + 1], 40) {
                        i = matching(i + 1) + 1
                    } else {
                        i += 1
                    }
                    continue
                case "fn":
                    let start = itemStart ?? t.location
                    guard i + 1 < tokens.count, tokens[i + 1].isIdentifier else { i += 1; continue }
                    let nameTok = tokens[i + 1]
                    var end = nameTok.end
                    if let (k, isBody) = bodyOrTerminator(from: i + 2) {
                        let close = isBody ? matching(k) : k
                        end = tokens[close].end
                        i = close + 1
                    } else { i += 2 }
                    let isTest = attrs.contains { a in
                        a == "#[test]" || a.hasSuffix("::test]") || a.hasPrefix("#[tokio::test") || a.hasPrefix("#[test_case") || a.hasPrefix("#[rstest")
                    }
                    let kind: OutlineSymbol.Kind = (container == .impl || container == .traitType) ? .method : .function
                    let name = word(nameTok)
                    items.append(OutlineSymbol(id: makeID(name, kind, start), name: name, kind: kind,
                                               range: NSRange(location: start, length: end - start),
                                               nameRange: nameTok.range, isTest: isTest, modulePath: modulePath))
                case "struct", "enum", "union", "trait", "type":
                    let start = itemStart ?? t.location
                    guard i + 1 < tokens.count, tokens[i + 1].isIdentifier else { i += 1; continue }
                    let nameTok = tokens[i + 1]
                    let kind: OutlineSymbol.Kind = w == "struct" ? .structType : w == "enum" ? .enumType : w == "union" ? .unionType : w == "trait" ? .traitType : .typeAlias
                    var end = nameTok.end
                    var children: [OutlineSymbol] = []
                    let name = word(nameTok)
                    if let (k, isBody) = bodyOrTerminator(from: i + 2) {
                        if isBody {
                            if kind == .traitType {
                                i = k + 1
                                children = parseItems(container: .traitType, modulePath: modulePath)
                                end = i < tokens.count ? tokens[i].end : text.length
                                i += 1
                            } else {
                                let close = matching(k)
                                if kind == .enumType || kind == .structType {
                                    children = members(from: k + 1, to: close, kind: kind == .enumType ? .variant : .field, modulePath: modulePath + [name])
                                }
                                end = tokens[close].end
                                i = close + 1
                            }
                        } else {
                            end = tokens[k].end
                            i = k + 1
                        }
                    } else { i += 2 }
                    items.append(OutlineSymbol(id: makeID(name, kind, start), name: name, kind: kind,
                                               range: NSRange(location: start, length: end - start),
                                               nameRange: nameTok.range, children: children, modulePath: modulePath))
                case "impl":
                    let start = itemStart ?? t.location
                    var k = i + 1
                    if k < tokens.count, isPunct(tokens[k], 60) { // skip impl<...>
                        var depth = 0
                        while k < tokens.count {
                            if isPunct(tokens[k], 60) { depth += 1 }
                            else if isPunct(tokens[k], 62) { depth -= 1; if depth == 0 { k += 1; break } }
                            k += 1
                        }
                    }
                    guard let (bodyIdx, isBody) = bodyOrTerminator(from: k), isBody else { i += 1; continue }
                    let headerStart = k < tokens.count ? tokens[k].location : t.end
                    var header = text.substring(with: NSRange(location: headerStart, length: max(0, tokens[bodyIdx].location - headerStart)))
                    if let whereRange = header.range(of: " where ") ?? header.range(of: "\nwhere") { header = String(header[..<whereRange.lowerBound]) }
                    header = header.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                    let nameTok = k < tokens.count ? tokens[k] : t
                    i = bodyIdx + 1
                    let children = parseItems(container: .impl, modulePath: modulePath)
                    let end = i < tokens.count ? tokens[i].end : text.length
                    i += 1
                    let name = "impl " + header
                    items.append(OutlineSymbol(id: makeID(name, .impl, start), name: name, kind: .impl,
                                               range: NSRange(location: start, length: end - start),
                                               nameRange: nameTok.range, children: children, modulePath: modulePath))
                case "mod":
                    let start = itemStart ?? t.location
                    guard i + 1 < tokens.count, tokens[i + 1].isIdentifier else { i += 1; continue }
                    let nameTok = tokens[i + 1]
                    let name = word(nameTok)
                    var children: [OutlineSymbol] = []
                    var end = nameTok.end
                    if i + 2 < tokens.count, isPunct(tokens[i + 2], 123) {
                        i += 3
                        children = parseItems(container: .module, modulePath: modulePath + [name])
                        end = i < tokens.count ? tokens[i].end : text.length
                        i += 1
                    } else {
                        if i + 2 < tokens.count { end = tokens[i + 2].end }
                        i += 3
                    }
                    items.append(OutlineSymbol(id: makeID(name, .module, start), name: name, kind: .module,
                                               range: NSRange(location: start, length: end - start),
                                               nameRange: nameTok.range, children: children, modulePath: modulePath))
                case "const", "static":
                    if i + 1 < tokens.count, tokens[i + 1].kind == .keyword, ["fn", "unsafe", "async", "extern"].contains(word(tokens[i + 1])) {
                        if itemStart == nil { itemStart = t.location }
                        i += 1
                        continue
                    }
                    let start = itemStart ?? t.location
                    var k = i + 1
                    if k < tokens.count, tokens[k].kind == .keyword, word(tokens[k]) == "mut" { k += 1 }
                    guard k < tokens.count, tokens[k].isIdentifier || word(tokens[k]) == "_" else { i += 1; continue }
                    let nameTok = tokens[k]
                    var end = nameTok.end
                    var m = k + 1
                    var depth = 0
                    while m < tokens.count {
                        let tm = tokens[m]
                        if tm.kind == .punctuation && tm.length == 1 {
                            let ch = text.character(at: tm.location)
                            if ch == 123 || ch == 40 || ch == 91 { depth += 1 }
                            else if ch == 125 || ch == 41 || ch == 93 { depth -= 1; if depth < 0 { break } }
                            else if ch == 59 && depth == 0 { end = tm.end; break }
                        }
                        m += 1
                    }
                    i = m + 1
                    let kind: OutlineSymbol.Kind = w == "const" ? .constant : .staticVar
                    let name = word(nameTok)
                    items.append(OutlineSymbol(id: makeID(name, kind, start), name: name, kind: kind,
                                               range: NSRange(location: start, length: end - start),
                                               nameRange: nameTok.range, modulePath: modulePath))
                case "use":
                    var m = i + 1
                    while m < tokens.count, !isPunct(tokens[m], 59) {
                        if isPunct(tokens[m], 123) { m = matching(m) }
                        m += 1
                    }
                    i = m + 1
                default:
                    i += 1
                }
                attrs = []
                itemStart = nil
            }
            return items
        }

        /// Struct fields / enum variants between `from` and `to` (exclusive token indices).
        func members(from: Int, to: Int, kind: OutlineSymbol.Kind, modulePath: [String]) -> [OutlineSymbol] {
            var result: [OutlineSymbol] = []
            var k = from
            var expectName = true
            while k < to {
                let t = tokens[k]
                if t.kind == .attribute { k += 1; continue }
                if t.kind == .keyword && word(t) == "pub" {
                    if k + 1 < to, isPunct(tokens[k + 1], 40) { k = matching(k + 1) + 1 } else { k += 1 }
                    continue
                }
                if expectName && t.isIdentifier {
                    let name = word(t)
                    result.append(OutlineSymbol(id: (modulePath + [name]).joined(separator: "::") + "#\(kind.rawValue)@\(t.location)",
                                                name: name, kind: kind, range: t.range, nameRange: t.range, modulePath: modulePath))
                    expectName = false
                    k += 1
                    continue
                }
                if t.kind == .punctuation && t.length == 1 {
                    let ch = text.character(at: t.location)
                    if ch == 123 || ch == 40 || ch == 91 || ch == 60 {
                        if ch == 60 {
                            var depth = 0
                            while k < to {
                                if isPunct(tokens[k], 60) { depth += 1 } else if isPunct(tokens[k], 62) { depth -= 1; if depth == 0 { break } }
                                k += 1
                            }
                        } else {
                            k = matching(k)
                        }
                    } else if ch == 44 {
                        expectName = true
                    }
                }
                k += 1
            }
            return result
        }
    }
}

extension Array where Element == OutlineSymbol {
    /// Deepest symbol whose range contains the offset.
    func innermost(containing offset: Int) -> [OutlineSymbol] {
        for s in self where s.kind != .mark {
            if offset >= s.range.location && offset <= NSMaxRange(s.range) {
                return [s] + s.children.innermost(containing: offset)
            }
        }
        return []
    }
}

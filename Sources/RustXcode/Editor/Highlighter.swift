import AppKit

extension NSAttributedString.Key {
    static let rxPlaceholder = NSAttributedString.Key("rxPlaceholder")
    static let rxPlaceholderDelimiter = NSAttributedString.Key("rxPlaceholderDelimiter")
}

struct SemanticToken {
    var start: Int
    var length: Int
    var kind: TokenKind
}

/// Lexical + semantic highlighting applied incrementally to an NSTextStorage.
@MainActor
final class SyntaxHighlighter {
    let language: SourceLanguage
    private(set) var tokens: [Token] = []
    private var effective: [TokenKind] = []
    private var semantic: [Int: SemanticToken] = [:]
    private var regularFont = EditorTheme.font()
    private var boldFont = EditorTheme.font(weight: .bold)
    private var paragraphStyle = NSParagraphStyle()

    init(language: SourceLanguage) {
        self.language = language
        updateFonts()
    }

    func updateFonts() {
        regularFont = EditorTheme.font()
        boldFont = EditorTheme.font(weight: .bold)
        let style = NSMutableParagraphStyle()
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: regularFont]).width
        style.defaultTabInterval = spaceWidth * CGFloat(AppSettings.shared.tabWidth)
        style.tabStops = []
        style.lineHeightMultiple = AppSettings.shared.lineHeight
        paragraphStyle = style
    }

    var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: regularFont, .foregroundColor: EditorTheme.text, .paragraphStyle: paragraphStyle]
    }

    private func attributes(for kind: TokenKind) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [.foregroundColor: EditorTheme.color(for: kind)]
        if EditorTheme.isBold(kind) { a[.font] = boldFont }
        if kind == .url { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        return a
    }

    private func computeEffective(_ toks: [Token]) -> [TokenKind] {
        if semantic.isEmpty { return toks.map(\.kind) }
        return toks.map { t in
            if t.isIdentifier, t.kind != .keyword, let s = semantic[t.location] { return s.kind }
            return t.kind
        }
    }

    // MARK: Full / incremental highlighting

    func highlightAll(_ storage: NSTextStorage) {
        let text = storage.string as NSString
        tokens = Lexer.tokenize(text, language: language)
        effective = computeEffective(tokens)
        apply(storage, range: NSRange(location: 0, length: text.length))
    }

    /// Called after characters changed. `editedRange` is in post-edit coordinates.
    func didEdit(_ storage: NSTextStorage, editedRange: NSRange, delta: Int) {
        let text = storage.string as NSString
        let loc = editedRange.location
        let newEnd = NSMaxRange(editedRange)
        let oldEnd = newEnd - delta

        // Shift semantic tokens so stale results stay roughly aligned until refreshed.
        if !semantic.isEmpty {
            var shifted: [Int: SemanticToken] = [:]
            shifted.reserveCapacity(semantic.count)
            for (_, s) in semantic {
                if s.start + s.length <= loc { shifted[s.start] = s }
                else if s.start >= oldEnd { var t = s; t.start += delta; shifted[t.start] = t }
            }
            semantic = shifted
        }

        let old = tokens, oldEff = effective
        let new = Lexer.tokenize(text, language: language)
        let newEff = computeEffective(new)

        var p = 0
        let minCount = min(old.count, new.count)
        while p < minCount, old[p] == new[p], oldEff[p] == newEff[p], new[p].end < loc { p += 1 }
        var q = 0
        while q < old.count - p, q < new.count - p {
            let o = old[old.count - 1 - q], nn = new[new.count - 1 - q]
            if Int(o.start) + delta == Int(nn.start), o.length == nn.length, o.kind == nn.kind,
               oldEff[old.count - 1 - q] == newEff[new.count - 1 - q], Int(nn.start) >= newEnd {
                q += 1
            } else { break }
        }
        func mapOld(_ x: Int) -> Int { x <= loc ? x : (x >= oldEnd ? x + delta : newEnd) }
        var from = loc, to = newEnd
        if p < new.count { from = min(from, new[p].location) }
        if p < old.count { from = min(from, old[p].location) }
        let lastNew = new.count - q - 1
        if lastNew >= p, lastNew < new.count { to = max(to, new[lastNew].end) }
        let lastOld = old.count - q - 1
        if lastOld >= p, lastOld < old.count { to = max(to, mapOld(old[lastOld].end)) }

        tokens = new
        effective = newEff

        // Extend to whole lines.
        let lineRange = text.lineRange(for: NSRange(location: max(0, min(from, text.length)), length: max(0, min(to, text.length) - min(from, text.length))))
        apply(storage, range: lineRange)
    }

    func setSemanticTokens(_ list: [SemanticToken], storage: NSTextStorage) {
        var map: [Int: SemanticToken] = [:]
        map.reserveCapacity(list.count)
        for s in list { map[s.start] = s }
        semantic = map
        let newEff = computeEffective(tokens)
        var changed: [Int] = []
        for k in 0..<min(newEff.count, effective.count) where newEff[k] != effective[k] { changed.append(k) }
        effective = newEff
        guard !changed.isEmpty else { return }
        let length = storage.length
        storage.beginEditing()
        for k in changed {
            let t = tokens[k]
            guard t.end <= length else { continue }
            storage.addAttributes([.font: regularFont, .foregroundColor: EditorTheme.text], range: t.range)
            storage.addAttributes(attributes(for: newEff[k]), range: t.range)
        }
        storage.endEditing()
    }

    private func apply(_ storage: NSTextStorage, range: NSRange) {
        let length = storage.length
        guard range.length > 0, NSMaxRange(range) <= length else {
            if length == 0 { return }
            return apply(storage, range: NSRange(location: 0, length: length))
        }
        storage.beginEditing()
        storage.setAttributes(baseAttributes, range: range)
        // First token that ends after range start.
        var lo = 0, hi = tokens.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tokens[mid].end <= range.location { lo = mid + 1 } else { hi = mid }
        }
        var k = lo
        let rangeEnd = NSMaxRange(range)
        var touchedPlaceholder = false
        while k < tokens.count {
            let t = tokens[k]
            if t.location >= rangeEnd { break }
            let kind = effective[k]
            if kind != .plain && kind != .identifier && kind != .punctuation {
                let r = NSIntersectionRange(t.range, range)
                if r.length > 0 {
                    if kind == .placeholder {
                        touchedPlaceholder = true
                        if t.length >= 4, t.end <= length {
                            storage.addAttribute(.rxPlaceholder, value: true, range: t.range)
                            storage.addAttribute(.rxPlaceholderDelimiter, value: true, range: NSRange(location: t.location, length: 2))
                            storage.addAttribute(.rxPlaceholderDelimiter, value: true, range: NSRange(location: t.end - 2, length: 2))
                        }
                    } else {
                        storage.addAttributes(attributes(for: kind), range: r)
                    }
                }
            }
            k += 1
        }
        storage.endEditing()
        let ns = storage.string as NSString
        if touchedPlaceholder || ns.range(of: "#>", options: [], range: range).location != NSNotFound
            || ns.range(of: "<#", options: [], range: range).location != NSNotFound {
            for lm in storage.layoutManagers {
                lm.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
                lm.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            }
        }
    }
}

import Foundation

enum TokenKind: UInt8 {
    case plain, identifier, punctuation
    case keyword, string, character, number
    case comment, docComment, mark, url
    case attribute, lifetime, macro
    case typeDeclaration, otherDeclaration
    case projectType, projectFunction, projectConstant, projectVariable
    case otherType, otherFunction, otherConstant, otherVariable
    case placeholder, heading

    var isComment: Bool { self == .comment || self == .docComment || self == .mark || self == .url }
    var isLiteral: Bool { self == .string || self == .character || self == .number }
}

struct Token: Equatable {
    var start: Int32
    var length: Int32
    var kind: TokenKind
    var isIdentifier: Bool = false

    @inline(__always) var location: Int { Int(start) }
    @inline(__always) var end: Int { Int(start) + Int(length) }
    var range: NSRange { NSRange(location: Int(start), length: Int(length)) }
}

enum SourceLanguage: String {
    case rust, toml, markdown, plain

    init(url: URL) {
        switch url.pathExtension.lowercased() {
        case "rs": self = .rust
        case "toml": self = .toml
        case "md", "markdown": self = .markdown
        default:
            self = url.lastPathComponent == "Cargo.lock" ? .toml : .plain
        }
    }

    var displayName: String {
        switch self {
        case .rust: return "Rust Source"
        case .toml: return "TOML Configuration"
        case .markdown: return "Markdown Text"
        case .plain: return "Plain Text"
        }
    }

    var lineComment: String? {
        switch self {
        case .rust: return "//"
        case .toml: return "#"
        default: return nil
        }
    }
}

enum Lexer {
    static func tokenize(_ text: NSString, language: SourceLanguage) -> [Token] {
        let n = text.length
        guard n > 0 else { return [] }
        var chars = [UInt16](repeating: 0, count: n)
        text.getCharacters(&chars, range: NSRange(location: 0, length: n))
        return chars.withUnsafeBufferPointer { buf in
            switch language {
            case .rust: return RustLexer.tokenize(buf)
            case .toml: return TomlLexer.tokenize(buf)
            case .markdown: return MarkdownLexer.tokenize(buf)
            case .plain: return []
            }
        }
    }
}

// MARK: - Character helpers

@inline(__always) func isIdentStart(_ c: UInt16) -> Bool {
    (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 95 || (c >= 0x80 && c != 0x2028 && c != 0x2029 && c != 0xA0 && c != 0xFEFF)
}
@inline(__always) func isIdentChar(_ c: UInt16) -> Bool { isIdentStart(c) || (c >= 48 && c <= 57) }
@inline(__always) func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
@inline(__always) func isHexDigit(_ c: UInt16) -> Bool { isDigit(c) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70) }
@inline(__always) func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 12 }
@inline(__always) func isUpper(_ c: UInt16) -> Bool { c >= 65 && c <= 90 }
@inline(__always) func isLower(_ c: UInt16) -> Bool { c >= 97 && c <= 122 }

private extension UInt16 {
    static let quote: UInt16 = 34, apostrophe: UInt16 = 39, slash: UInt16 = 47, star: UInt16 = 42
    static let backslash: UInt16 = 92, hash: UInt16 = 35, newline: UInt16 = 10, cr: UInt16 = 13
    static let lbracket: UInt16 = 91, rbracket: UInt16 = 93, bang: UInt16 = 33, lt: UInt16 = 60, gt: UInt16 = 62
    static let colon: UInt16 = 58, dot: UInt16 = 46, lparen: UInt16 = 40, equals: UInt16 = 61, minus: UInt16 = 45
}

// MARK: - Rust

enum IdentClass: UInt8 {
    case keyword, declFunction, declType, declOther, keepDecl, primitive, stdType, stdConstant
}

enum RustLexer {
    static func packKey(_ c: UnsafeBufferPointer<UInt16>, _ start: Int, _ len: Int) -> UInt64? {
        guard len <= 10 else { return nil }
        var key = UInt64(len)
        for k in 0..<len {
            let ch = c[start + k]
            let code: UInt64
            if ch >= 97 && ch <= 122 { code = UInt64(ch - 96) }
            else if ch >= 65 && ch <= 90 { code = UInt64(ch - 65 + 27) }
            else if ch >= 48 && ch <= 57 { code = UInt64(ch - 48 + 53) }
            else if ch == 95 { code = 63 }
            else { return nil }
            key = (key << 6) | code
        }
        return key
    }

    static func packKey(_ s: String) -> UInt64? {
        let u = Array(s.utf16)
        return u.withUnsafeBufferPointer { packKey($0, 0, u.count) }
    }

    static let keywords: [String] = [
        "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum",
        "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move",
        "mut", "pub", "ref", "return", "self", "Self", "static", "struct", "super", "trait", "true",
        "type", "unsafe", "use", "where", "while", "yield", "union", "try", "gen", "box", "become",
        "macro", "abstract", "final", "override", "priv", "typeof", "unsized", "virtual", "do",
    ]

    static let primitives = ["i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32", "u64",
                             "u128", "usize", "f16", "f32", "f64", "f128", "bool", "char", "str"]

    static let stdTypes = [
        "String", "Vec", "Option", "Result", "Box", "Rc", "Arc", "Weak", "RefCell", "Cell", "HashMap",
        "HashSet", "BTreeMap", "BTreeSet", "VecDeque", "BinaryHeap", "LinkedList", "Some", "None", "Ok",
        "Err", "Default", "Clone", "Copy", "Debug", "Display", "Iterator", "IntoIterator", "From", "Into",
        "TryFrom", "TryInto", "ToString", "ToOwned", "PartialEq", "Eq", "PartialOrd", "Ord", "Hash",
        "Hasher", "Send", "Sync", "Sized", "Unpin", "Fn", "FnMut", "FnOnce", "Drop", "Error", "Path",
        "PathBuf", "Mutex", "RwLock", "Duration", "Instant", "SystemTime", "Ordering", "Cow", "PhantomData",
        "Pin", "Future", "Formatter", "AsRef", "AsMut", "Borrow", "BorrowMut", "Deref", "DerefMut", "Add",
        "Sub", "Mul", "Div", "Rem", "Neg", "Not", "Index", "IndexMut", "Range", "File", "OsString",
        "OsStr", "CString", "CStr", "Any", "TypeId", "Infallible", "NonNull", "ManuallyDrop", "MaybeUninit",
        "Wrapping", "Reverse", "Entry", "Chars", "Lines", "Bytes", "Read", "Write", "BufRead", "BufReader",
        "BufWriter", "Stdin", "Stdout", "Stderr", "Command", "Child", "Thread", "JoinHandle", "Sender",
        "Receiver", "AtomicBool", "AtomicUsize", "AtomicU64", "AtomicI32", "Condvar", "Barrier", "Once",
        "OnceCell", "OnceLock", "LazyLock", "LazyCell", "ExitCode", "Termination", "FromStr", "Extend",
        "FromIterator", "DoubleEndedIterator", "ExactSizeIterator", "Peekable", "Rev", "Enumerate",
        "Zip", "Map", "Filter", "Chain", "Cycle", "Take", "Skip", "Ipv4Addr", "Ipv6Addr", "SocketAddr",
        "TcpStream", "TcpListener", "UdpSocket", "Poll", "Context", "Waker",
    ]

    static let stdConstants = ["MAX", "MIN", "EPSILON", "NAN", "INFINITY", "NEG_INFINITY", "BITS", "PI", "E"]

    static let table: [UInt64: IdentClass] = {
        var t: [UInt64: IdentClass] = [:]
        for k in keywords { if let key = packKey(k) { t[key] = .keyword } }
        for k in ["struct", "enum", "trait", "type", "union"] { t[packKey(k)!] = .declType }
        t[packKey("fn")!] = .declFunction
        for k in ["mod", "const", "static", "let"] { t[packKey(k)!] = .declOther }
        for k in ["mut", "ref", "pub", "unsafe", "async", "extern"] { t[packKey(k)!] = .keepDecl }
        for k in primitives { t[packKey(k)!] = .primitive }
        for k in stdTypes { if let key = packKey(k) { t[key] = .stdType } }
        for k in stdConstants { if let key = packKey(k) { t[key] = .stdConstant } }
        return t
    }()

    static let longStdTypes: Set<String> = Set(stdTypes.filter { $0.utf16.count > 10 })

    enum DeclState { case none, function, type, other }

    static func tokenize(_ c: UnsafeBufferPointer<UInt16>) -> [Token] {
        let n = c.count
        var tokens: [Token] = []
        tokens.reserveCapacity(n / 5)
        var i = 0
        var decl = DeclState.none
        var prevChar: UInt16 = 0            // last char of previous significant token
        var prevWasPathSep = false          // previous significant token was `::`
        var pathQualifierIsStd = false      // identifier before `::` was a std type
        var lastIdentWasStdType = false

        @inline(__always) func emit(_ s: Int, _ e: Int, _ k: TokenKind, ident: Bool = false) {
            if e > s { tokens.append(Token(start: Int32(s), length: Int32(e - s), kind: k, isIdentifier: ident)) }
        }

        func emitComment(_ s: Int, _ e: Int, _ kind: TokenKind) {
            // Split out URLs and MARK: annotations like Xcode does.
            var segStart = s
            var j = s
            while j < e {
                let ch = c[j]
                if ch == 104 /* h */, j + 7 < e, c[j+1] == 116, c[j+2] == 116, c[j+3] == 112,
                   (c[j+4] == 58 && c[j+5] == 47 && c[j+6] == 47) || (c[j+4] == 115 && c[j+5] == 58 && c[j+6] == 47 && c[j+7] == 47) {
                    var k = j
                    while k < e, !isSpace(c[k]), c[k] != 41, c[k] != 62, c[k] != .quote, c[k] != 93 { k += 1 }
                    emit(segStart, j, kind)
                    emit(j, k, .url)
                    segStart = k
                    j = k
                    continue
                }
                if ch == 77 /* M */, j + 4 < e, c[j+1] == 65, c[j+2] == 82, c[j+3] == 75, c[j+4] == 58 {
                    var k = j
                    while k < e, c[k] != .newline { k += 1 }
                    emit(segStart, j, kind)
                    emit(j, k, .mark)
                    segStart = k
                    j = k
                    continue
                }
                j += 1
            }
            emit(segStart, e, kind)
        }

        func scanQuoted(from start: Int) -> Int {
            // `start` points at the opening quote.
            var j = start + 1
            while j < n {
                let ch = c[j]
                if ch == .backslash { j += 2; continue }
                if ch == .quote { return j + 1 }
                j += 1
            }
            return n
        }

        func scanRaw(from start: Int) -> Int? {
            // `start` points at 'r'. Returns end index or nil if not a raw string.
            var j = start + 1
            var hashes = 0
            while j < n, c[j] == .hash { hashes += 1; j += 1 }
            guard j < n, c[j] == .quote else { return nil }
            j += 1
            while j < n {
                if c[j] == .quote {
                    var k = j + 1
                    var h = 0
                    while h < hashes, k < n, c[k] == .hash { h += 1; k += 1 }
                    if h == hashes { return k }
                }
                j += 1
            }
            return n
        }

        func scanCharLiteral(from start: Int) -> Int? {
            // `start` points at the apostrophe. Returns end or nil if it is a lifetime.
            guard start + 1 < n else { return nil }
            let next = c[start + 1]
            if next == .backslash {
                var j = start + 2
                while j < n, j < start + 14, c[j] != .apostrophe, c[j] != .newline { j += 1 }
                return (j < n && c[j] == .apostrophe) ? j + 1 : nil
            }
            if start + 2 < n, c[start + 2] == .apostrophe, next != .newline { return start + 3 }
            if next >= 0xD800, next <= 0xDBFF, start + 3 < n, c[start + 3] == .apostrophe { return start + 4 }
            return nil
        }

        func nextSignificant(after j: Int) -> Int {
            var k = j
            while k < n, isSpace(c[k]) { k += 1 }
            return k
        }

        while i < n {
            let ch = c[i]
            if isSpace(ch) { i += 1; continue }

            // Comments
            if ch == .slash, i + 1 < n {
                if c[i + 1] == .slash {
                    var j = i + 2
                    while j < n, c[j] != .newline { j += 1 }
                    let isDoc = (i + 2 < n && c[i + 2] == .bang) || (i + 2 < n && c[i + 2] == .slash && !(i + 3 < n && c[i + 3] == .slash))
                    emitComment(i, j, isDoc ? .docComment : .comment)
                    i = j
                    continue
                }
                if c[i + 1] == .star {
                    var depth = 1
                    var j = i + 2
                    let isDoc = (j < n && (c[j] == .bang || (c[j] == .star && !(j + 1 < n && c[j + 1] == .slash))))
                    while j < n, depth > 0 {
                        if c[j] == .slash, j + 1 < n, c[j + 1] == .star { depth += 1; j += 2; continue }
                        if c[j] == .star, j + 1 < n, c[j + 1] == .slash { depth -= 1; j += 2; continue }
                        j += 1
                    }
                    emitComment(i, j, isDoc ? .docComment : .comment)
                    i = j
                    continue
                }
            }

            // Strings
            if ch == .quote {
                let e = scanQuoted(from: i)
                emit(i, e, .string)
                prevChar = .quote; decl = .none; prevWasPathSep = false
                i = e
                continue
            }

            // Prefixed literals: b"..", b'..', br#".."#, r#".."#, c"..", cr"..", raw identifiers r#name
            if ch == 98 /* b */ || ch == 114 /* r */ || ch == 99 /* c */, i + 1 < n {
                let n1 = c[i + 1]
                var end: Int? = nil
                var kind = TokenKind.string
                if ch == 114 /* r */ {
                    if n1 == .quote || (n1 == .hash && i + 2 < n && (c[i + 2] == .quote || c[i + 2] == .hash)) {
                        end = scanRaw(from: i)
                    }
                } else {
                    if n1 == .quote { end = scanQuoted(from: i + 1) }
                    else if ch == 98, n1 == .apostrophe, let e = scanCharLiteral(from: i + 1) { end = e; kind = .character }
                    else if n1 == 114, i + 2 < n, c[i + 2] == .quote || c[i + 2] == .hash { end = scanRaw(from: i + 1) }
                }
                if let e = end {
                    emit(i, e, kind)
                    prevChar = .quote; decl = .none; prevWasPathSep = false
                    i = e
                    continue
                }
            }

            // Char literals and lifetimes
            if ch == .apostrophe {
                if let e = scanCharLiteral(from: i) {
                    emit(i, e, .character)
                    i = e
                } else if i + 1 < n, isIdentStart(c[i + 1]) {
                    var j = i + 1
                    while j < n, isIdentChar(c[j]) { j += 1 }
                    emit(i, j, .lifetime)
                    i = j
                } else {
                    emit(i, i + 1, .punctuation)
                    i += 1
                }
                prevChar = .apostrophe; prevWasPathSep = false
                continue
            }

            // Numbers
            if isDigit(ch) {
                var j = i + 1
                if ch == 48, j < n, c[j] == 120 || c[j] == 111 || c[j] == 98 { // 0x 0o 0b
                    j += 1
                    while j < n, isHexDigit(c[j]) || c[j] == 95 { j += 1 }
                } else {
                    while j < n, isDigit(c[j]) || c[j] == 95 { j += 1 }
                    if j + 1 < n, c[j] == .dot, isDigit(c[j + 1]) {
                        j += 1
                        while j < n, isDigit(c[j]) || c[j] == 95 { j += 1 }
                    }
                    if j < n, c[j] == 101 || c[j] == 69 { // exponent
                        var k = j + 1
                        if k < n, c[k] == 43 || c[k] == .minus { k += 1 }
                        if k < n, isDigit(c[k]) {
                            j = k
                            while j < n, isDigit(c[j]) || c[j] == 95 { j += 1 }
                        }
                    }
                }
                while j < n, isIdentChar(c[j]) { j += 1 } // type suffix
                emit(i, j, .number)
                prevChar = 48; decl = .none; prevWasPathSep = false
                i = j
                continue
            }

            // Identifiers & keywords
            if isIdentStart(ch) {
                var start = i
                var rawIdent = false
                if ch == 114, i + 2 < n, c[i + 1] == .hash, isIdentStart(c[i + 2]) { rawIdent = true; start = i + 2 }
                var j = start + 1
                while j < n, isIdentChar(c[j]) { j += 1 }
                let len = j - start
                var cls: IdentClass? = nil
                if !rawIdent {
                    if let key = packKey(c, start, len) { cls = table[key] }
                    else if len > 10, isUpper(c[start]) {
                        let s = String(utf16CodeUnits: c.baseAddress! + start, count: len)
                        if longStdTypes.contains(s) { cls = .stdType }
                        else if s == "macro_rules" { cls = nil }
                    }
                }
                let nextIdx = nextSignificant(after: j)
                let nextCh: UInt16 = nextIdx < n ? c[nextIdx] : 0
                let next2: UInt16 = nextIdx + 1 < n ? c[nextIdx + 1] : 0
                var kind = TokenKind.identifier
                var end = j
                var newDecl = DeclState.none
                var thisIsStdType = false

                switch cls {
                case .keyword?, .declFunction?, .declType?, .declOther?, .keepDecl?:
                    kind = .keyword
                    switch cls! {
                    case .declFunction: newDecl = .function
                    case .declType: newDecl = .type
                    case .declOther: newDecl = .other
                    case .keepDecl: newDecl = decl
                    default: newDecl = .none
                    }
                    // `union` and other contextual keywords are only keywords before an identifier.
                    if len == 5, c[start] == 117, !isIdentStart(nextCh) { kind = .identifier; newDecl = .none }
                default:
                    if decl != .none, prevChar != .dot {
                        kind = (decl == .type) ? .typeDeclaration : .otherDeclaration
                    } else if nextCh == .bang && next2 != .equals {
                        kind = .macro
                        end = nextIdx + 1
                    } else if cls == .primitive {
                        kind = .otherType
                    } else if isUpper(c[start]) {
                        var allCaps = len >= 2
                        if allCaps {
                            for k in start..<j where isLower(c[k]) { allCaps = false; break }
                        }
                        if allCaps {
                            kind = (cls == .stdConstant || (prevWasPathSep && pathQualifierIsStd)) ? .otherConstant : .projectConstant
                        } else if cls == .stdType {
                            kind = .otherType
                            thisIsStdType = true
                        } else if cls == .stdConstant {
                            kind = .otherConstant
                        } else {
                            kind = .projectType
                        }
                    } else if nextCh == .lparen || (nextCh == .colon && next2 == .colon && nextIdx + 2 < n && c[nextIdx + 2] == .lt) {
                        kind = (prevWasPathSep && pathQualifierIsStd) ? .otherFunction : .projectFunction
                    } else if prevChar == .dot {
                        kind = .projectVariable
                    } else if cls == .stdConstant, prevWasPathSep {
                        kind = .otherConstant
                    }
                }
                tokens.append(Token(start: Int32(i), length: Int32(end - i), kind: kind, isIdentifier: true))
                decl = newDecl
                prevChar = kind == .macro ? .bang : 97
                prevWasPathSep = false
                lastIdentWasStdType = thisIsStdType || kind == .otherType
                i = end
                continue
            }

            // Attributes #[...] / #![...]
            if ch == .hash, i + 1 < n, c[i + 1] == .lbracket || (c[i + 1] == .bang && i + 2 < n && c[i + 2] == .lbracket) {
                var j = i + (c[i + 1] == .bang ? 3 : 2)
                var depth = 1
                while j < n, depth > 0 {
                    let cj = c[j]
                    if cj == .quote { j = scanQuoted(from: j); continue }
                    if cj == .lbracket { depth += 1 } else if cj == .rbracket { depth -= 1 }
                    j += 1
                }
                emit(i, j, .attribute)
                decl = .none; prevChar = .rbracket; prevWasPathSep = false
                i = j
                continue
            }

            // Xcode-style placeholders <#name#>
            if ch == .lt, i + 1 < n, c[i + 1] == .hash {
                var j = i + 2
                var closed = false
                while j + 1 < n, c[j] != .newline {
                    if c[j] == .hash, c[j + 1] == .gt { closed = true; break }
                    j += 1
                }
                if closed {
                    emit(i, j + 2, .placeholder)
                    i = j + 2
                    prevChar = 97; decl = .none
                    continue
                }
            }

            // Punctuation
            var plen = 1
            if i + 1 < n {
                let n1 = c[i + 1]
                if (ch == .colon && n1 == .colon) || (ch == .minus && n1 == .gt) || (ch == .equals && n1 == .gt) { plen = 2 }
            }
            emit(i, i + plen, .punctuation)
            if ch == .colon && plen == 2 {
                prevWasPathSep = true
                pathQualifierIsStd = lastIdentWasStdType
            } else {
                prevWasPathSep = false
            }
            decl = .none
            prevChar = ch
            lastIdentWasStdType = false
            i += plen
        }
        return tokens
    }
}

// MARK: - TOML

enum TomlLexer {
    static func tokenize(_ c: UnsafeBufferPointer<UInt16>) -> [Token] {
        let n = c.count
        var tokens: [Token] = []
        var i = 0
        var lineStart = true
        func emit(_ s: Int, _ e: Int, _ k: TokenKind) { if e > s { tokens.append(Token(start: Int32(s), length: Int32(e - s), kind: k)) } }
        while i < n {
            let ch = c[i]
            if ch == .newline { lineStart = true; i += 1; continue }
            if ch == 32 || ch == 9 || ch == .cr { i += 1; continue }
            if ch == .hash {
                var j = i; while j < n, c[j] != .newline { j += 1 }
                emit(i, j, .comment); i = j; continue
            }
            if ch == .quote || ch == .apostrophe {
                let triple = i + 2 < n && c[i + 1] == ch && c[i + 2] == ch
                var j = i + (triple ? 3 : 1)
                while j < n {
                    if ch == .quote, c[j] == .backslash { j += 2; continue }
                    if c[j] == ch {
                        if !triple { j += 1; break }
                        if j + 2 < n, c[j + 1] == ch, c[j + 2] == ch { j += 3; break }
                    }
                    if !triple, c[j] == .newline { break }
                    j += 1
                }
                emit(i, min(j, n), .string); i = min(j, n); lineStart = false; continue
            }
            if lineStart && ch == .lbracket {
                var j = i; while j < n, c[j] != .newline, !(c[j] == .rbracket && !(j + 1 < n && c[j + 1] == .rbracket)) { j += 1 }
                if j < n, c[j] == .rbracket { j += 1 }
                emit(i, j, .keyword); i = j; lineStart = false; continue
            }
            if lineStart && (isIdentChar(ch) || ch == .minus) {
                var j = i; while j < n, isIdentChar(c[j]) || c[j] == .minus || c[j] == .dot { j += 1 }
                emit(i, j, .otherDeclaration); i = j; lineStart = false; continue
            }
            if isDigit(ch) || ((ch == .minus || ch == 43) && i + 1 < n && isDigit(c[i + 1])) {
                var j = i + 1; while j < n, isIdentChar(c[j]) || c[j] == .dot || c[j] == .minus || c[j] == .colon || c[j] == 43 { j += 1 }
                emit(i, j, .number); i = j; lineStart = false; continue
            }
            if isIdentStart(ch) {
                var j = i; while j < n, isIdentChar(c[j]) || c[j] == .minus { j += 1 }
                let word = String(utf16CodeUnits: c.baseAddress! + i, count: j - i)
                emit(i, j, (word == "true" || word == "false") ? .keyword : .identifier)
                i = j; lineStart = false; continue
            }
            lineStart = false
            i += 1
        }
        return tokens
    }
}

// MARK: - Markdown

enum MarkdownLexer {
    static func tokenize(_ c: UnsafeBufferPointer<UInt16>) -> [Token] {
        let n = c.count
        var tokens: [Token] = []
        var i = 0
        var inFence = false
        func emit(_ s: Int, _ e: Int, _ k: TokenKind) { if e > s { tokens.append(Token(start: Int32(s), length: Int32(e - s), kind: k)) } }
        while i < n {
            var lineEnd = i
            while lineEnd < n, c[lineEnd] != .newline { lineEnd += 1 }
            if lineEnd - i >= 3, c[i] == 96, c[i + 1] == 96, c[i + 2] == 96 {
                emit(i, lineEnd, .keyword)
                inFence.toggle()
            } else if inFence {
                emit(i, lineEnd, .string)
            } else if c[i] == .hash {
                emit(i, lineEnd, .heading)
            } else {
                var j = i
                while j < lineEnd {
                    if c[j] == 96 {
                        var k = j + 1
                        while k < lineEnd, c[k] != 96 { k += 1 }
                        emit(j, min(k + 1, lineEnd), .string)
                        j = k + 1
                        continue
                    }
                    if c[j] == .lbracket {
                        var k = j + 1
                        while k < lineEnd, c[k] != .rbracket { k += 1 }
                        if k + 1 < lineEnd, c[k + 1] == .lparen {
                            var m = k + 2
                            while m < lineEnd, c[m] != 41 { m += 1 }
                            emit(j, min(m + 1, lineEnd), .url)
                            j = m + 1
                            continue
                        }
                    }
                    j += 1
                }
            }
            i = lineEnd + 1
        }
        return tokens
    }
}

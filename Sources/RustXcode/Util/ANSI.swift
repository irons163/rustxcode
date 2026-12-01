import AppKit

/// Incremental ANSI SGR → NSAttributedString converter for console and build logs.
struct ANSIRenderer {
    var baseFont: NSFont
    var baseColor: NSColor
    private var bold = false
    private var italic = false
    private var underline = false
    private var dim = false
    private var fg: NSColor?
    private var bg: NSColor?
    private var carry = ""

    init(font: NSFont, color: NSColor) {
        baseFont = font
        baseColor = color
    }

    static let palette: [NSColor] = [
        NSColor(srgbRed: 0.25, green: 0.25, blue: 0.25, alpha: 1), // black (visible on dark bg)
        NSColor(srgbRed: 0.90, green: 0.30, blue: 0.27, alpha: 1), // red
        NSColor(srgbRed: 0.30, green: 0.72, blue: 0.36, alpha: 1), // green
        NSColor(srgbRed: 0.85, green: 0.65, blue: 0.20, alpha: 1), // yellow
        NSColor(srgbRed: 0.30, green: 0.52, blue: 0.95, alpha: 1), // blue
        NSColor(srgbRed: 0.75, green: 0.40, blue: 0.85, alpha: 1), // magenta
        NSColor(srgbRed: 0.25, green: 0.70, blue: 0.80, alpha: 1), // cyan
        NSColor(srgbRed: 0.80, green: 0.80, blue: 0.80, alpha: 1), // white
    ]

    static func stripped(_ s: String) -> String {
        guard s.contains("\u{1B}") else { return s }
        var out = ""
        out.reserveCapacity(s.count)
        var it = s.unicodeScalars.makeIterator()
        while let c = it.next() {
            if c == "\u{1B}" {
                guard let next = it.next() else { break }
                if next == "[" {
                    while let t = it.next() { if (0x40...0x7E).contains(t.value) { break } }
                } else if next == "]" {
                    while let t = it.next() { if t == "\u{07}" || t == "\u{1B}" { break } }
                }
            } else {
                out.unicodeScalars.append(c)
            }
        }
        return out
    }

    private var currentAttributes: [NSAttributedString.Key: Any] {
        var font = baseFont
        if bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        var color = fg ?? baseColor
        if dim { color = color.withAlphaComponent(0.6) }
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let bg { attrs[.backgroundColor] = bg }
        if underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        return attrs
    }

    mutating func reset() {
        bold = false; italic = false; underline = false; dim = false; fg = nil; bg = nil; carry = ""
    }

    mutating func render(_ input: String) -> NSAttributedString {
        let text = carry + input
        carry = ""
        let result = NSMutableAttributedString()
        var segment = ""
        let scalars = Array(text.unicodeScalars)
        var i = 0
        func flush() {
            if !segment.isEmpty {
                result.append(NSAttributedString(string: segment, attributes: currentAttributes))
                segment = ""
            }
        }
        while i < scalars.count {
            let c = scalars[i]
            if c == "\u{1B}" {
                if i + 1 >= scalars.count { carry = String(String.UnicodeScalarView(scalars[i...])); break }
                let next = scalars[i + 1]
                if next == "[" {
                    var j = i + 2
                    while j < scalars.count, !(0x40...0x7E).contains(scalars[j].value) { j += 1 }
                    if j >= scalars.count { carry = String(String.UnicodeScalarView(scalars[i...])); break }
                    let params = String(String.UnicodeScalarView(scalars[(i + 2)..<j]))
                    if scalars[j] == "m" {
                        flush()
                        applySGR(params)
                    }
                    i = j + 1
                    continue
                } else if next == "]" {
                    var j = i + 2
                    while j < scalars.count, scalars[j] != "\u{07}", scalars[j] != "\u{1B}" { j += 1 }
                    i = min(j + 1, scalars.count)
                    if i < scalars.count, scalars[i - 1] == "\u{1B}" { i += 1 }
                    continue
                } else {
                    i += 2
                    continue
                }
            } else if c == "\r" {
                // Treat lone carriage returns (progress bars) as nothing; CRLF stays a newline.
                i += 1
                continue
            } else if c == "\u{07}" || c == "\u{08}" {
                i += 1
                continue
            }
            segment.unicodeScalars.append(c)
            i += 1
        }
        flush()
        return result
    }

    private mutating func applySGR(_ params: String) {
        let codes = params.isEmpty ? [0] : params.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        var k = 0
        while k < codes.count {
            let code = codes[k]
            switch code {
            case 0: bold = false; italic = false; underline = false; dim = false; fg = nil; bg = nil
            case 1: bold = true
            case 2: dim = true
            case 3: italic = true
            case 4: underline = true
            case 22: bold = false; dim = false
            case 23: italic = false
            case 24: underline = false
            case 30...37: fg = Self.palette[code - 30]
            case 39: fg = nil
            case 40...47: bg = Self.palette[code - 40].withAlphaComponent(0.35)
            case 49: bg = nil
            case 90...97: fg = Self.palette[code - 90].blended(withFraction: 0.25, of: .white)
            case 100...107: bg = Self.palette[code - 100].withAlphaComponent(0.35)
            case 38, 48:
                var color: NSColor?
                if k + 1 < codes.count, codes[k + 1] == 5, k + 2 < codes.count {
                    color = Self.color256(codes[k + 2]); k += 2
                } else if k + 1 < codes.count, codes[k + 1] == 2, k + 4 < codes.count {
                    color = NSColor(srgbRed: CGFloat(codes[k + 2]) / 255, green: CGFloat(codes[k + 3]) / 255, blue: CGFloat(codes[k + 4]) / 255, alpha: 1)
                    k += 4
                }
                if code == 38 { fg = color } else { bg = color?.withAlphaComponent(0.35) }
            default: break
            }
            k += 1
        }
    }

    private static func color256(_ n: Int) -> NSColor {
        if n < 8 { return palette[n] }
        if n < 16 { return palette[n - 8].blended(withFraction: 0.25, of: .white) ?? palette[n - 8] }
        if n < 232 {
            let v = n - 16
            let r = v / 36, g = (v / 6) % 6, b = v % 6
            func c(_ x: Int) -> CGFloat { x == 0 ? 0 : CGFloat(55 + x * 40) / 255 }
            return NSColor(srgbRed: c(r), green: c(g), blue: c(b), alpha: 1)
        }
        let gray = CGFloat(8 + (n - 232) * 10) / 255
        return NSColor(white: gray, alpha: 1)
    }
}

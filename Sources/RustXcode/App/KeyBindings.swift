import AppKit
import SwiftUI

struct KeyModifiers: OptionSet, Codable, Hashable {
    let rawValue: Int
    static let command = KeyModifiers(rawValue: 1)
    static let shift = KeyModifiers(rawValue: 2)
    static let option = KeyModifiers(rawValue: 4)
    static let control = KeyModifiers(rawValue: 8)

    var eventModifiers: EventModifiers {
        var m: EventModifiers = []
        if contains(.command) { m.insert(.command) }
        if contains(.shift) { m.insert(.shift) }
        if contains(.option) { m.insert(.option) }
        if contains(.control) { m.insert(.control) }
        return m
    }

    /// Xcode's order: ⌃⌥⇧⌘
    var symbols: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
    }
}

/// A keyboard shortcut stored as data so it can be customized in Settings > Key Bindings.
struct KeyBinding: Codable, Hashable {
    var key: String
    var modifiers: KeyModifiers

    static let specialKeys: [String: KeyEquivalent] = [
        "←": .leftArrow, "→": .rightArrow, "↑": .upArrow, "↓": .downArrow, "↩": .return, "⇥": .tab,
        "Space": .space, "⌦": .deleteForward, "⎋": .escape, "Home": .home, "End": .end, "PageUp": .pageUp, "PageDown": .pageDown,
    ]

    var keyEquivalent: KeyEquivalent? {
        if let special = Self.specialKeys[key] { return special }
        if key.hasPrefix("F"), let n = Int(key.dropFirst()), (1...19).contains(n),
           let scalar = UnicodeScalar(UInt32(NSF1FunctionKey + n - 1)) {
            return KeyEquivalent(Character(scalar))
        }
        guard let c = key.first, key.count == 1 else { return nil }
        return KeyEquivalent(c)
    }

    var shortcut: KeyboardShortcut? {
        keyEquivalent.map { KeyboardShortcut($0, modifiers: modifiers.eventModifiers) }
    }

    var display: String {
        modifiers.symbols + (key.count == 1 ? key.uppercased() : key)
    }

    /// Build a binding from a key-down event (for the shortcut recorder).
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: KeyModifiers = []
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.control) { mods.insert(.control) }
        if flags.contains(.shift) { mods.insert(.shift) }
        guard let chars = event.charactersIgnoringModifiers, let scalar = chars.unicodeScalars.first else { return nil }
        var key: String
        switch Int(scalar.value) {
        case NSLeftArrowFunctionKey: key = "←"
        case NSRightArrowFunctionKey: key = "→"
        case NSUpArrowFunctionKey: key = "↑"
        case NSDownArrowFunctionKey: key = "↓"
        case NSHomeFunctionKey: key = "Home"
        case NSEndFunctionKey: key = "End"
        case NSPageUpFunctionKey: key = "PageUp"
        case NSPageDownFunctionKey: key = "PageDown"
        case NSDeleteFunctionKey: key = "⌦"
        case NSF1FunctionKey...NSF19FunctionKey: key = "F\(Int(scalar.value) - NSF1FunctionKey + 1)"
        case 13, 3: key = "↩"
        case 9, 25: key = "⇥"
        case 32: key = "Space"
        default:
            key = chars.lowercased()
            // Shifted symbols ("{", "\"") already encode Shift in the character.
            if mods.contains(.shift), let base = event.characters(byApplyingModifiers: []), base.lowercased() != key, !key.first!.isLetter {
                mods.remove(.shift)
            }
        }
        let isFunctionKey = key.hasPrefix("F") && key.count > 1
        guard !mods.subtracting(.shift).isEmpty || isFunctionKey else { return nil }
        self.key = key
        self.modifiers = mods
    }

    init(key: String, modifiers: KeyModifiers) {
        self.key = key
        self.modifiers = modifiers
    }
}

struct CommandInfo: Identifiable, Hashable {
    let id: String
    let title: String
    let menu: String
    let defaultBinding: KeyBinding?
}

@MainActor
@Observable
final class KeyBindings {
    static let shared = KeyBindings()

    private struct Stored: Codable {
        var overrides: [String: KeyBinding]
        var cleared: Set<String>
    }

    private(set) var overrides: [String: KeyBinding] = [:]
    private(set) var cleared: Set<String> = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: "keyBindings"), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            overrides = stored.overrides
            cleared = stored.cleared
        }
    }

    static let registry: [String: CommandInfo] = Dictionary(uniqueKeysWithValues: CommandRegistry.all.map { ($0.id, $0) })

    func binding(_ id: String) -> KeyBinding? {
        if cleared.contains(id) { return nil }
        return overrides[id] ?? Self.registry[id]?.defaultBinding
    }

    func shortcut(_ id: String) -> KeyboardShortcut? { binding(id)?.shortcut }

    func isCustomized(_ id: String) -> Bool { overrides[id] != nil || cleared.contains(id) }

    func set(_ id: String, _ binding: KeyBinding?) {
        if let binding {
            cleared.remove(id)
            if binding == Self.registry[id]?.defaultBinding { overrides.removeValue(forKey: id) } else { overrides[id] = binding }
        } else {
            overrides.removeValue(forKey: id)
            cleared.insert(id)
        }
        save()
    }

    func reset(_ id: String) {
        overrides.removeValue(forKey: id)
        cleared.remove(id)
        save()
    }

    func resetAll() {
        overrides = [:]
        cleared = []
        save()
    }

    /// Other commands using the same shortcut.
    func conflicts(for id: String) -> [CommandInfo] {
        guard let b = binding(id) else { return [] }
        return CommandRegistry.all.filter { $0.id != id && binding($0.id) == b }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Stored(overrides: overrides, cleared: cleared)) {
            UserDefaults.standard.set(data, forKey: "keyBindings")
        }
    }
}

// MARK: - Shortcut recorder

struct ShortcutRecorder: NSViewRepresentable {
    let binding: KeyBinding?
    let onChange: (KeyBinding?) -> Void

    func makeNSView(context: Context) -> RecorderView {
        let v = RecorderView()
        v.onChange = onChange
        return v
    }

    func updateNSView(_ view: RecorderView, context: Context) {
        view.binding = binding
        view.onChange = onChange
        view.needsDisplay = true
    }

    final class RecorderView: NSView {
        var binding: KeyBinding?
        var onChange: ((KeyBinding?) -> Void)?
        private var recording = false { didSet { needsDisplay = true } }

        override var acceptsFirstResponder: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 110, height: 20) }

        override func mouseDown(with event: NSEvent) {
            recording = true
            window?.makeFirstResponder(self)
        }

        override func resignFirstResponder() -> Bool {
            recording = false
            return super.resignFirstResponder()
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard recording else { return super.performKeyEquivalent(with: event) }
            keyDown(with: event)
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard recording else { return super.keyDown(with: event) }
            switch event.keyCode {
            case 53: recording = false                       // Esc cancels
            case 51, 117: recording = false; onChange?(nil)  // Delete clears
            default:
                if let b = KeyBinding(event: event) {
                    recording = false
                    onChange?(b)
                } else {
                    NSSound.beep()
                }
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            let r = bounds.insetBy(dx: 0.5, dy: 0.5)
            (recording ? NSColor.controlAccentColor.withAlphaComponent(0.15) : NSColor.controlBackgroundColor).setFill()
            let path = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            path.fill()
            (recording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
            path.stroke()
            let text = recording ? "Type shortcut…" : (binding?.display ?? "—")
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: recording ? NSColor.controlAccentColor : NSColor.labelColor]
            let size = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
        }
    }
}

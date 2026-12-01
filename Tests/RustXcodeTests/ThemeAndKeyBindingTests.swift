import XCTest
import AppKit
import SwiftUI
@testable import RustXcode

@MainActor
final class ThemeTests: XCTestCase {
    private func resolve(_ color: NSColor, dark: Bool) -> String {
        var hex = ""
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            hex = (color.usingColorSpace(.sRGB) ?? color).hexString
        }
        return hex
    }

    func testHexRoundTrip() {
        XCTAssertEqual(NSColor(hexString: "FC5FA3")?.hexString, "FC5FA3")
        XCTAssertEqual(NSColor(hexString: "#FFFFFFD9")?.hexString, "FFFFFFD9")
        XCTAssertNil(NSColor(hexString: "nope"))
    }

    func testThemesDriveEditorColors() {
        let tm = ThemeManager.shared
        let (oldLight, oldDark) = (tm.lightThemeID, tm.darkThemeID)
        defer { tm.lightThemeID = oldLight; tm.darkThemeID = oldDark }

        tm.lightThemeID = "Default (Light)"
        tm.darkThemeID = "Default (Dark)"
        XCTAssertEqual(resolve(EditorTheme.keyword, dark: false), "9B2393")
        XCTAssertEqual(resolve(EditorTheme.keyword, dark: true), "FC5FA3")
        XCTAssertEqual(resolve(EditorTheme.background, dark: true), "1F1F24")

        tm.darkThemeID = "Midnight"
        XCTAssertEqual(resolve(EditorTheme.background, dark: true), "0B0D12")
        XCTAssertEqual(resolve(EditorTheme.background, dark: false), "FFFFFF")

        // Custom themes: duplicate a built-in, edit a color, use it, delete it.
        let custom = tm.duplicate(tm.theme("Default (Dark)")!)
        XCTAssertFalse(custom.builtIn)
        tm.setColor(custom.id, .keyword, NSColor(hexString: "00FF00")!)
        tm.darkThemeID = custom.id
        XCTAssertEqual(resolve(EditorTheme.keyword, dark: true), "00FF00")
        tm.delete(custom.id)
        XCTAssertNil(tm.theme(custom.id))
        XCTAssertEqual(tm.darkThemeID, "Default (Dark)")
    }

    func testBuiltInsDefineEveryColor() {
        for theme in ThemeLibrary.builtIns {
            for key in ThemeKey.allCases {
                XCTAssertNotNil(theme.colors[key.rawValue].flatMap(NSColor.init(hexString:)), "\(theme.name) lacks \(key)")
            }
        }
    }
}

@MainActor
final class KeyBindingTests: XCTestCase {
    func testRegistryDefaultsMatchXcode() {
        let ids = CommandRegistry.all.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "duplicate command ids")
        let kb = KeyBindings.shared
        kb.resetAll()
        XCTAssertEqual(kb.binding("product.run")?.display, "⌘R")
        XCTAssertEqual(kb.binding("product.cleanBuildFolder")?.display, "⇧⌘K")
        XCTAssertEqual(kb.binding("editor.fold")?.display, "⌥⌘←")
        XCTAssertEqual(kb.binding("debug.stepOver")?.display, "F6")
        XCTAssertEqual(kb.binding("view.navigator.0")?.display, "⌘1")
        XCTAssertEqual(kb.binding("view.inspector.2")?.display, "⌥⌘3")
        for c in CommandRegistry.all { XCTAssertNotNil(kb.shortcut(c.id), c.id) }
    }

    func testOverrideConflictAndReset() {
        let kb = KeyBindings.shared
        kb.resetAll()
        defer { kb.resetAll() }
        kb.set("product.build", KeyBinding(key: "r", modifiers: [.command]))
        XCTAssertEqual(kb.binding("product.build")?.display, "⌘R")
        XCTAssertTrue(kb.isCustomized("product.build"))
        XCTAssertEqual(kb.conflicts(for: "product.build").map(\.id), ["product.run"])
        kb.set("product.run", nil)
        XCTAssertNil(kb.shortcut("product.run"))
        XCTAssertTrue(kb.conflicts(for: "product.build").isEmpty)
        kb.reset("product.run")
        XCTAssertEqual(kb.binding("product.run")?.display, "⌘R")
        // Setting a binding back to its default isn't a customization.
        kb.set("product.build", KeyBinding(key: "b", modifiers: [.command]))
        XCTAssertFalse(kb.isCustomized("product.build"))
    }

    func testRecordingFromKeyEvents() {
        func event(_ chars: String, _ ignoring: String, _ flags: NSEvent.ModifierFlags, keyCode: UInt16 = 0) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: chars, charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: keyCode)!
        }
        XCTAssertEqual(KeyBinding(event: event("r", "r", [.command]))?.display, "⌘R")
        XCTAssertEqual(KeyBinding(event: event("K", "K", [.command, .shift]))?.display, "⇧⌘K")
        XCTAssertNil(KeyBinding(event: event("a", "a", [])), "plain letters aren't shortcuts")
        let f6 = String(Character(UnicodeScalar(UInt32(NSF6FunctionKey))!))
        XCTAssertEqual(KeyBinding(event: event(f6, f6, []))?.display, "F6")
        let left = String(Character(UnicodeScalar(UInt32(NSLeftArrowFunctionKey))!))
        XCTAssertEqual(KeyBinding(event: event(left, left, [.command, .option]))?.display, "⌥⌘←")
    }
}

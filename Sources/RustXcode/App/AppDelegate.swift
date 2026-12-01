import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?

    func applicationWillFinishLaunching(_ notification: Notification) {
        ShellEnvironment.warmUp()
        MainActor.assumeIsolated {
            _ = ThemeManager.shared        // load the user's light/dark editor themes
            _ = KeyBindings.shared         // and custom key bindings
        }
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": true])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        installKeyMonitor()
        DispatchQueue.global(qos: .utility).async { _ = DebuggerModel.resolvedDAPPath }

        // Command-line: `RustXcode /path/to/crate`
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                for path in args where FileManager.default.fileExists(atPath: path) {
                    WindowRouter.shared.openProject(URL(fileURLWithPath: path))
                }
                // Like Xcode: only keep the welcome window when no project is open.
                let hasWorkspace = NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix(WindowID.workspace) == true && $0.isVisible }
                if hasWorkspace || !AppSettings.shared.showWelcomeAtLaunch {
                    for w in NSApp.windows where w.identifier?.rawValue == WindowID.welcome { w.close() }
                }
            }
        }
        // If nothing ended up on screen (e.g. restored state had no windows), show Welcome like Xcode.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            MainActor.assumeIsolated {
                if !NSApp.windows.contains(where: { $0.isVisible && $0.frame.height > 100 }) {
                    WindowRouter.shared.showWelcome()
                }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls { WindowRouter.shared.openProject(url) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainActor.assumeIsolated { WindowRouter.shared.showWelcome() } }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            for ws in WorkspaceRegistry.shared.all where !ws.prepareToClose() { return .terminateCancel }
            return .terminateNow
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            for ws in WorkspaceRegistry.shared.all { ws.close() }
        }
    }

    /// ⌘W closes the current editor tab (Xcode behavior); ⇧⌘W closes the window.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command, event.charactersIgnoringModifiers == "w" else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let window = NSApp.keyWindow,
                      let ws = WorkspaceRegistry.shared.all.first(where: { $0.window === window }),
                      !ws.tabs.isEmpty || ws.panes.count > 1 else { return false }
                ws.closeActiveTab()
                return true
            }
            return handled ? nil : event
        }
    }
}

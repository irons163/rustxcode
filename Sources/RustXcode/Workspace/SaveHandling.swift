import AppKit

/// What to do with a document that couldn't be saved.
enum SaveFailureChoice {
    case overwrite, discard, cancel

    @MainActor
    static func ask(_ doc: EditorDocument, _ error: Error) -> SaveFailureChoice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if case DocumentError.changedOnDisk = error {
            alert.messageText = "“\(doc.name)” was changed or deleted by another application."
            alert.informativeText = "Saving replaces the version on disk with yours. Discarding loses your unsaved changes."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Save Anyway")
            alert.addButton(withTitle: "Discard My Changes").hasDestructiveAction = true
            switch alert.runModal() {
            case .alertSecondButtonReturn: return .overwrite
            case .alertThirdButtonReturn: return .discard
            default: return .cancel
            }
        }
        alert.messageText = "“\(doc.name)” couldn’t be saved."
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard My Changes").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn ? .discard : .cancel
    }
}

/// Adds `windowShouldClose` to a SwiftUI window, forwarding everything else to SwiftUI's delegate.
@MainActor
final class WindowCloseGuard: NSObject, NSWindowDelegate {
    private(set) weak var window: NSWindow?
    /// SwiftUI owns its delegate; holding it here keeps forwarding valid while this replaces it.
    private let original: (any NSWindowDelegate)?
    private let canClose: () -> Bool

    init(window: NSWindow, canClose: @escaping () -> Bool) {
        self.window = window
        original = window.delegate
        self.canClose = canClose
        super.init()
        window.delegate = self
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard canClose() else { return false }
        return original?.windowShouldClose?(sender) ?? true
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }
}

import AppKit

/// Output shown in the debug area console, plus stdin forwarding while a program runs.
@MainActor
@Observable
final class ConsoleModel {
    /// `error` is a message from RustXcode or the debugger; `stderr` is the program's own.
    enum Kind { case stdout, stderr, system, debugger, error, input, debuggerInput }

    enum OutputFilter: String, CaseIterable, Identifiable {
        case all = "All Output", debugger = "Debugger Output", target = "Target Output"
        var id: Self { self }

        func includes(_ kind: Kind) -> Bool {
            switch (self, kind) {
            case (.all, _): true
            case (.target, .stdout), (.target, .stderr), (.target, .input): true
            case (.target, _): false
            case (.debugger, .stdout), (.debugger, .stderr), (.debugger, .input): false
            case (.debugger, _): true
            }
        }
    }

    private struct Entry {
        var text: NSAttributedString
        var kind: Kind
        /// Goes on its own line, whatever is shown before it.
        var startsLine: Bool
    }

    /// The output that is shown, plus pending user input.
    @ObservationIgnored let storage = NSTextStorage()
    /// Everything that was printed, including what the output filter hides.
    @ObservationIgnored private var entries: [Entry] = []
    @ObservationIgnored private var entriesLength = 0
    var output: OutputFilter = .all { didSet { if output != oldValue { rebuild() } } }
    var revision = 0
    var acceptsInput = false
    var filter = ""
    /// Characters before this offset are program output; after it is pending user input.
    @ObservationIgnored private(set) var outputEnd = 0
    @ObservationIgnored var inputHandler: ((String) -> Void)?
    @ObservationIgnored var eofHandler: (() -> Void)?
    @ObservationIgnored var debuggerCommandHandler: ((String) -> Void)?
    @ObservationIgnored private var renderer = ANSIRenderer(font: ConsoleModel.font, color: .labelColor)
    @ObservationIgnored private var errRenderer = ANSIRenderer(font: ConsoleModel.font, color: NSColor(hex: 0xE5483E))

    static var font: NSFont { NSFont.monospacedSystemFont(ofSize: max(10, CGFloat(AppSettings.shared.fontSize) - 1), weight: .regular) }

    /// All output, whatever the filter shows.
    var fullText: String {
        entries.reduce(into: "") { result, entry in
            if entry.startsLine, !result.isEmpty, !result.hasSuffix("\n") { result += "\n" }
            result += entry.text.string
        }
    }

    func append(_ text: String, kind: Kind = .stdout) { append(text, kind: kind, startsLine: false) }

    private func append(_ text: String, kind: Kind, startsLine: Bool) {
        guard !text.isEmpty else { return }
        let attributed: NSAttributedString
        switch kind {
        case .stdout: attributed = renderer.render(text)
        case .stderr: attributed = errRenderer.render(text)
        case .system:
            attributed = NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: NSColor.secondaryLabelColor])
        case .error:
            attributed = NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: NSColor(hex: 0xE5483E)])
        case .debugger:
            attributed = NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: NSColor.labelColor])
        case .input, .debuggerInput:
            attributed = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: Self.font.pointSize, weight: .semibold), .foregroundColor: NSColor.labelColor])
        }
        let entry = Entry(text: attributed, kind: kind, startsLine: startsLine)
        entries.append(entry)
        entriesLength += attributed.length
        show(entry)
        trimIfNeeded()
        revision += 1
    }

    /// Insert an entry before the pending input, if the filter includes it.
    private func show(_ entry: Entry) {
        guard output.includes(entry.kind) else { return }
        var at = min(outputEnd, storage.length)
        if entry.startsLine, at > 0, (storage.string as NSString).character(at: at - 1) != 10 {
            storage.insert(NSAttributedString(string: "\n", attributes: [.font: Self.font]), at: at)
            at += 1
        }
        storage.insert(entry.text, at: at)
        outputEnd = at + entry.text.length
    }

    /// Show the recorded output again after the filter changed, keeping what the user is typing.
    private func rebuild() {
        storage.beginEditing()
        storage.deleteCharacters(in: NSRange(location: 0, length: min(outputEnd, storage.length)))
        outputEnd = 0
        for entry in entries { show(entry) }
        storage.endEditing()
        revision += 1
    }

    /// Show the debugger prompt (once, on its own line) while the program is paused.
    func showPrompt(_ prompt: String = "(lldb) ") {
        guard entries.last?.text.string != prompt else { return }
        append(prompt, kind: .debugger, startsLine: true)
    }

    /// Remove an unused prompt left at the end of the output when the program resumes.
    func removeTrailingPrompt(_ prompt: String = "(lldb) ") {
        guard let last = entries.last, last.text.string == prompt else { return }
        entries.removeLast()
        entriesLength -= last.text.length
        guard output.includes(last.kind), outputEnd >= last.text.length, outputEnd <= storage.length else { return }
        storage.deleteCharacters(in: NSRange(location: outputEnd - last.text.length, length: last.text.length))
        outputEnd -= last.text.length
        revision += 1
    }

    func appendLine(_ text: String, kind: Kind = .system) {
        append(text + "\n", kind: kind, startsLine: true)
    }

    /// Called by the console view when the user presses Return.
    func submitInput() {
        let ns = storage.string as NSString
        guard outputEnd <= ns.length else { return }
        let line = ns.substring(from: outputEnd)
        storage.replaceCharacters(in: NSRange(location: outputEnd, length: ns.length - outputEnd), with: "")
        if let debuggerCommandHandler, !acceptsInput {
            append(line + "\n", kind: .debuggerInput)
            debuggerCommandHandler(line)
        } else {
            append(line + "\n", kind: .input)
            inputHandler?(line + "\n")
        }
    }

    func sendEOF() { eofHandler?() }

    func canEdit(range: NSRange) -> Bool {
        (acceptsInput || debuggerCommandHandler != nil) && range.location >= outputEnd
    }

    func clear() {
        let ns = storage.string as NSString
        let pending = outputEnd < ns.length ? ns.substring(from: outputEnd) : ""
        storage.setAttributedString(NSAttributedString(string: pending, attributes: [.font: Self.font, .foregroundColor: NSColor.labelColor]))
        outputEnd = 0
        entries = []
        entriesLength = 0
        renderer.reset()
        errRenderer.reset()
        revision += 1
    }

    private func trimIfNeeded() {
        let limit = 2_000_000
        if storage.length > limit {
            let cut = storage.length - limit / 2
            storage.deleteCharacters(in: NSRange(location: 0, length: cut))
            outputEnd = max(0, outputEnd - cut)
        }
        guard entriesLength > limit else { return }
        var dropped = 0
        while dropped < entries.count - 1, entriesLength > limit / 2 {
            entriesLength -= entries[dropped].text.length
            dropped += 1
        }
        entries.removeFirst(dropped)
        if entriesLength > limit, let last = entries.last {
            let cut = last.text.length - limit / 2
            entries[0].text = last.text.attributedSubstring(from: NSRange(location: cut, length: limit / 2))
            entriesLength = limit / 2
        }
    }
}

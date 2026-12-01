import Foundation

/// The pseudo terminal a program runs in under the debugger. LLDB opens `path` as the
/// program's stdin/stdout/stderr (`target.input-path` etc.), and the console reads and
/// writes the master side, so the program sees a real TTY and console input reaches it.
///
/// (lldb-dap's `runInTerminal` launcher would do the same, but its FIFO handshake times
/// out with the lldb-dap that ships in current Xcode, so the app owns the terminal itself.)
final class DebugTerminal: @unchecked Sendable {
    /// Device path of the slave side, e.g. /dev/ttys012.
    let path: String
    private let master: Int32
    private var slave: Int32
    private let queue = DispatchQueue(label: "rx.debug-terminal")
    private var source: DispatchSourceRead?
    private var closed = false
    private let onOutput: @MainActor (Data) -> Void

    init?(onOutput: @escaping @MainActor (Data) -> Void) {
        guard let (master, slave) = ProcessRunner.openPTY(), let name = ptsname(master) else { return nil }
        self.master = master
        // Keep the slave open ourselves: until the program opens it, reading the master
        // would otherwise report end-of-file.
        self.slave = slave
        self.path = String(cString: name)
        self.onOutput = onOutput
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        source.setEventHandler { [weak self] in self?.drain() }
        self.source = source
        source.resume()
    }

    /// LLDB commands that make the launched program use this terminal.
    var lldbSettings: [String] {
        ["target.input-path", "target.output-path", "target.error-path"].map { "settings set \($0) \(path)" }
    }

    /// Forward everything currently readable to the console (runs on `queue`).
    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        var data = Data()
        while !closed {
            let n = buffer.withUnsafeMutableBytes { read(master, $0.baseAddress, $0.count) }
            if n > 0 { data.append(contentsOf: buffer[0..<n]) } else { break }
        }
        guard !data.isEmpty else { return }
        let handler = onOutput
        DispatchQueue.main.async { MainActor.assumeIsolated { handler(data) } }
    }

    func write(_ text: String) {
        let data = Data(text.utf8)
        queue.async { [self] in
            guard !closed else { return }
            data.withUnsafeBytes { _ = Darwin.write(master, $0.baseAddress, $0.count) }
        }
    }

    /// End of input (Ctrl-D for the line discipline).
    func sendEOF() { write("\u{4}") }

    /// Deliver any remaining output, close the terminal, then call `completion` on the main
    /// queue (after the delivered output, so "Program ended" comes last).
    func close(completion: (@MainActor () -> Void)? = nil) {
        queue.async { [self] in
            if !closed {
                drain()
                closed = true
                source?.cancel()
                source = nil
                Darwin.close(master)
                if slave >= 0 { Darwin.close(slave); slave = -1 }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion?() } }
        }
    }

    deinit {
        if !closed {
            source?.cancel()
            Darwin.close(master)
            if slave >= 0 { Darwin.close(slave) }
        }
    }
}

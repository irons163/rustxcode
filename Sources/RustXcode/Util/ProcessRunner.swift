import Foundation
import Darwin

/// Runs a child process and streams its output back on the main actor.
final class ProcessRunner: @unchecked Sendable {
    let process = Process()
    private var stdinHandle: FileHandle?
    private var ptyMaster: Int32 = -1
    private var readSources: [DispatchSourceRead] = []
    private let queue = DispatchQueue(label: "ProcessRunner.io")
    private var finishedStreams = 0
    private var expectedStreams = 0
    private var exitStatus: Int32?
    private var exitReason: Process.TerminationReason = .exit
    private var completion: (@MainActor (Int32, Process.TerminationReason) -> Void)?

    var onStdout: (@MainActor (Data) -> Void)?
    var onStderr: (@MainActor (Data) -> Void)?

    var isRunning: Bool { process.isRunning }
    var pid: Int32 { process.processIdentifier }

    init(executable: String, arguments: [String], directory: URL, environment: [String: String]? = nil) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = environment ?? ShellEnvironment.environment
    }

    /// Start using pipes. `usePTY` gives the child a pseudo terminal so interactive
    /// programs behave as they would in Terminal (unbuffered output, isatty == true).
    func start(usePTY: Bool = false, completion: @escaping @MainActor (Int32, Process.TerminationReason) -> Void) throws {
        self.completion = completion
        if usePTY, let (master, slave) = Self.openPTY() {
            ptyMaster = master
            let slaveHandle = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
            process.standardInput = slaveHandle
            process.standardOutput = slaveHandle
            process.standardError = slaveHandle
            stdinHandle = FileHandle(fileDescriptor: master, closeOnDealloc: false)
            expectedStreams = 1
            attachReader(fd: master, isError: false)
            process.terminationHandler = { [weak self] p in
                self?.queue.async { self?.processExited(p) }
            }
            try process.run()
            try? slaveHandle.close()
        } else {
            let out = Pipe(), err = Pipe(), inp = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = inp
            stdinHandle = inp.fileHandleForWriting
            _ = fcntl(inp.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            expectedStreams = 2
            attachReader(fd: out.fileHandleForReading.fileDescriptor, isError: false, keepAlive: out)
            attachReader(fd: err.fileHandleForReading.fileDescriptor, isError: true, keepAlive: err)
            process.terminationHandler = { [weak self] p in
                self?.queue.async { self?.processExited(p) }
            }
            try process.run()
        }
    }

    private func attachReader(fd: Int32, isError: Bool, keepAlive: AnyObject? = nil) {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        var buffer = [UInt8](repeating: 0, count: 65536)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                let data = Data(buffer[0..<n])
                let handler = isError ? self.onStderr : self.onStdout
                DispatchQueue.main.async { MainActor.assumeIsolated { handler?(data) } }
            } else if n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR) {
                source.cancel()
            }
        }
        source.setCancelHandler { [weak self] in
            _ = keepAlive
            self?.streamFinished()
        }
        readSources.append(source)
        source.resume()
    }

    private func streamFinished() {
        finishedStreams += 1
        maybeComplete()
    }

    private func processExited(_ p: Process) {
        exitStatus = p.terminationStatus
        exitReason = p.terminationReason
        if ptyMaster >= 0 {
            // EOF on a pty master is not reliable after the child exits; drain then cancel.
            queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.readSources.forEach { if !$0.isCancelled { $0.cancel() } }
            }
        }
        maybeComplete()
    }

    private func maybeComplete() {
        guard let status = exitStatus, finishedStreams >= expectedStreams, let completion else { return }
        self.completion = nil
        if ptyMaster >= 0 { close(ptyMaster); ptyMaster = -1 }
        let reason = exitReason
        DispatchQueue.main.async { MainActor.assumeIsolated { completion(status, reason) } }
    }

    func write(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        queue.async { [weak self] in try? self?.stdinHandle?.write(contentsOf: data) }
    }

    func closeInput() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.ptyMaster >= 0 {
                // Send EOF (Ctrl-D) to the line discipline.
                try? self.stdinHandle?.write(contentsOf: Data([4]))
            } else {
                try? self.stdinHandle?.close()
            }
        }
    }

    func interrupt() { if process.isRunning { process.interrupt() } }

    func terminate() {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if self?.process.isRunning == true { kill(pid, SIGKILL) }
        }
    }

    static func openPTY() -> (Int32, Int32)? {
        var master: Int32 = -1, slave: Int32 = -1
        var term = termios()
        cfmakeraw(&term)
        // Keep output post-processing (\n -> \r\n is undesirable, so leave OPOST off) and
        // enable canonical line editing without echo, as the console echoes locally.
        term.c_lflag = tcflag_t(ICANON | ISIG | IEXTEN)
        term.c_iflag = tcflag_t(ICRNL | IXON)
        term.c_oflag = 0
        term.c_cflag = tcflag_t(CREAD | CS8 | HUPCL)
        var size = winsize(ws_row: 40, ws_col: 120, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, &term, &size) == 0 else { return nil }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        return (master, slave)
    }
}

extension ProcessRunner {
    /// Run to completion and capture stdout as a string (for quick helper commands).
    static func capture(_ executable: String, _ arguments: [String], in directory: URL, timeout: TimeInterval = 30) async -> (status: Int32, stdout: String, stderr: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: executable)
                p.arguments = arguments
                p.currentDirectoryURL = directory
                p.environment = ShellEnvironment.environment
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch {
                    continuation.resume(returning: (-1, "", error.localizedDescription))
                    return
                }
                let output = CapturedOutput()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async { output.stdout = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                group.enter()
                DispatchQueue.global().async { output.stderr = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                if group.wait(timeout: .now() + timeout) == .timedOut, p.isRunning {
                    p.terminate()
                    // Don't wait forever for a child that ignores SIGTERM.
                    if group.wait(timeout: .now() + 1.5) == .timedOut, p.isRunning { kill(p.processIdentifier, SIGKILL) }
                }
                p.waitUntilExit()
                _ = group.wait(timeout: .now() + 1)     // a grandchild may still hold the pipes open
                continuation.resume(returning: (p.terminationStatus,
                                                String(decoding: output.stdout, as: UTF8.self),
                                                String(decoding: output.stderr, as: UTF8.self)))
            }
        }
    }
}

/// Output shared between the reader threads and the waiting thread.
private final class CapturedOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data(), err = Data()
    var stdout: Data { get { lock.withLock { out } } set { lock.withLock { out = newValue } } }
    var stderr: Data { get { lock.withLock { err } } set { lock.withLock { err = newValue } } }
}

/// Splits a byte stream into lines, keeping partial lines across chunks.
struct LineBuffer {
    private var pending = Data()

    mutating func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let idx = pending.firstIndex(of: 0x0A) {
            let lineData = pending[pending.startIndex..<idx]
            lines.append(String(decoding: lineData, as: UTF8.self))
            pending.removeSubrange(pending.startIndex...idx)
        }
        return lines
    }

    mutating func flush() -> String? {
        guard !pending.isEmpty else { return nil }
        defer { pending.removeAll() }
        return String(decoding: pending, as: UTF8.self)
    }
}

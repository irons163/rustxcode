import Foundation

/// GUI apps launched from Finder don't inherit the user's shell PATH, so cargo,
/// rustup and rust-analyzer would not be found. Resolve the login shell PATH once.
enum ShellEnvironment {
    nonisolated(unsafe) private static var cached: [String: String]?
    private static let lock = NSLock()

    static var environment: [String: String] {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let env = load()
        cached = env
        return env
    }

    /// Kick off resolution in the background at launch so later lookups are instant.
    static func warmUp() {
        DispatchQueue.global(qos: .userInitiated).async { _ = environment }
    }

    private static func load() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        var paths: [String] = []
        if let shellPath = loginShellPath() {
            paths.append(contentsOf: shellPath.split(separator: ":").map(String.init))
        }
        paths.append(contentsOf: (env["PATH"] ?? "").split(separator: ":").map(String.init))
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        paths.append(contentsOf: [
            "\(home)/.cargo/bin", "/opt/homebrew/bin", "/usr/local/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ])
        var seen = Set<String>()
        let unique = paths.filter { !$0.isEmpty && seen.insert($0).inserted }
        env["PATH"] = unique.joined(separator: ":")
        env.removeValue(forKey: "RUST_LOG")
        return env
    }

    private static func loginShellPath() -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-c", "printf '__PATH__%s__END__' \"$PATH\""]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(4)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning { process.terminate(); return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8),
              let start = text.range(of: "__PATH__"),
              let end = text.range(of: "__END__", range: start.upperBound..<text.endIndex)
        else { return nil }
        return String(text[start.upperBound..<end.lowerBound])
    }

    /// Locate an executable on the resolved PATH.
    static func which(_ name: String) -> String? {
        if name.contains("/") {
            return FileManager.default.isExecutableFile(atPath: name) ? name : nil
        }
        for dir in (environment["PATH"] ?? "").split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}

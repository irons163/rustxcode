import Foundation

struct LSPError: Error, CustomStringConvertible {
    var code: Int
    var message: String
    var description: String { "LSP error \(code): \(message)" }
}

/// Minimal JSON-RPC 2.0 client for language servers.
@MainActor
final class LSPClient {
    private let transport = JSONRPCTransport()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]

    var onNotification: ((String, JSON) -> Void)?
    var onRequest: ((String, JSON) -> JSON)?
    var onExit: ((Int32) -> Void)?
    var onLog: ((String) -> Void)?

    var isRunning: Bool { transport.isRunning }

    func start(executable: String, arguments: [String] = [], directory: URL) throws {
        transport.onMessage = { [weak self] msg in self?.handle(msg) }
        transport.onExit = { [weak self] status in
            guard let self else { return }
            for (_, c) in self.pending { c.resume(throwing: LSPError(code: -32099, message: "server exited")) }
            self.pending.removeAll()
            self.onExit?(status)
        }
        transport.onStderr = { [weak self] text in self?.onLog?(text) }
        try transport.start(executable: executable, arguments: arguments, directory: directory)
    }

    private func handle(_ msg: JSON) {
        if let id = msg["id"].int, msg["method"].isNull {
            guard let c = pending.removeValue(forKey: id) else { return }
            if !msg["error"].isNull {
                c.resume(throwing: LSPError(code: msg["error"]["code"].int ?? -1, message: msg["error"]["message"].string ?? ""))
            } else {
                c.resume(returning: msg["result"])
            }
            return
        }
        guard let method = msg["method"].string else { return }
        if !msg["id"].isNull {
            let result = onRequest?(method, msg["params"]) ?? .null
            transport.send(["jsonrpc": "2.0", "id": msg["id"], "result": result])
        } else {
            onNotification?(method, msg["params"])
        }
    }

    /// Sends a request; returns the id so callers can cancel.
    func request(_ method: String, _ params: JSON, idHandler: ((Int) -> Void)? = nil) async throws -> JSON {
        let id = nextID
        nextID += 1
        idHandler?(id)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            transport.send(["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params])
        }
    }

    func notify(_ method: String, _ params: JSON) {
        transport.send(["jsonrpc": "2.0", "method": .string(method), "params": params])
    }

    func cancel(_ id: Int) {
        guard pending[id] != nil else { return }
        notify("$/cancelRequest", ["id": .int(id)])
    }

    func shutdown() {
        guard transport.isRunning else { return }
        Task {
            _ = try? await request("shutdown", .null)
            notify("exit", .null)
            try? await Task.sleep(nanoseconds: 300_000_000)
            transport.terminate()
        }
    }

    func kill() { transport.terminate() }
}

import Foundation

/// JSON-RPC over the documented language server's stdio transport.
@MainActor final class CopilotRPC {
    enum Failure: LocalizedError {
        case disconnected, invalidResponse, timeout, rejected
        var errorDescription: String? {
            switch self {
            case .disconnected: "The Copilot server stopped."
            case .invalidResponse: "The Copilot server returned an invalid response."
            case .timeout: "Copilot did not respond in time."
            case .rejected: "Copilot could not complete the request."
            }
        }
    }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var gateTicket: UUID?
    private var pending: [Int: CheckedContinuation<Any, any Error>] = [:]
    private var bytes = Data()
    private var expected: Int?
    private var requestID = 0
    var notification: ((String, [String: Any]) -> Void)?
    var serverRequest: ((String, [String: Any]) -> Any?)?
    var stopped: (() -> Void)?

    init(executable: URL, arguments: [String] = ["--stdio"]) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = executable.deletingLastPathComponent()
        process.environment = ProcessInfo.processInfo.environment.filter { key, _ in
            ["HOME", "PATH", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL"].contains(key)
        }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            DispatchQueue.main.async { [weak self] in
                if data.isEmpty { self?.stop() }
                else { self?.receive(data) }
            }
        }
        do { gateTicket = try NetworkAccess.gate.start(process) }
        catch {
            output.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    func request(_ method: String, _ params: [String: Any] = [:], timeout: Duration = .seconds(8)) async throws -> Any {
        try Task.checkCancellation()
        requestID += 1
        let id = requestID
        let deadline = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.cancel(id, error: Failure.timeout)
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                pending[id] = continuation
                do { try send(["id": id, "method": method, "params": params]) }
                catch { pending.removeValue(forKey: id)?.resume(throwing: error) }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.cancel(id, error: CancellationError()) }
        }
    }

    func notify(_ method: String, _ params: [String: Any] = [:]) {
        try? send(["method": method, "params": params])
    }

    private func cancel(_ id: Int, error: any Error) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        notify("$/cancelRequest", ["id": id])
        continuation.resume(throwing: error)
    }

    private func send(_ fields: [String: Any]) throws {
        guard gateTicket != nil, process.isRunning else { throw Failure.disconnected }
        try NetworkAccess.requireOnline()
        var message = fields
        message["jsonrpc"] = "2.0"
        let body = try JSONSerialization.data(withJSONObject: message)
        var frame = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
        frame.append(body)
        try input.fileHandleForWriting.write(contentsOf: frame)
    }

    private func receive(_ data: Data) {
        guard gateTicket != nil else { return }
        bytes.append(data)
        let delimiter = Data([13, 10, 13, 10])
        while !bytes.isEmpty {
            if expected == nil {
                guard let separator = bytes.range(of: delimiter) else {
                    if bytes.count > 1024 { stop() }
                    return
                }
                let header = String(decoding: bytes[..<separator.lowerBound], as: UTF8.self)
                guard let lengthHeader = header.components(separatedBy: "\r\n").first(where: {
                    $0.lowercased().hasPrefix("content-length:")
                }), let length = Int(lengthHeader.dropFirst(15).trimmingCharacters(in: .whitespaces)),
                   (1...4_194_304).contains(length) else { stop(); return }
                expected = length
                bytes.removeSubrange(..<separator.upperBound)
            }
            guard let length = expected, bytes.count >= length else { return }
            let body = Data(bytes.prefix(length))
            bytes.removeFirst(length)
            expected = nil
            guard let message = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { stop(); return }
            handle(message)
        }
    }

    private func handle(_ message: [String: Any]) {
        if let method = message["method"] as? String {
            let params = message["params"] as? [String: Any] ?? [:]
            if let id = message["id"] {
                if let result = serverRequest?(method, params) { try? send(["id": id, "result": result]) }
                else { try? send(["id": id, "error": ["code": -32601, "message": "Method not supported"]]) }
            } else { notification?(method, params) }
        } else if let id = message["id"] as? Int, let continuation = pending.removeValue(forKey: id) {
            if message["error"] != nil { continuation.resume(throwing: Failure.rejected) }
            else if let result = message["result"] { continuation.resume(returning: result) }
            else { continuation.resume(throwing: Failure.invalidResponse) }
        }
    }

    func stop() {
        guard let ticket = gateTicket else { return }
        gateTicket = nil
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        NetworkAccess.gate.release(ticket)
        let requests = pending
        pending.removeAll()
        for request in requests.values { request.resume(throwing: Failure.disconnected) }
        stopped?()
    }
}

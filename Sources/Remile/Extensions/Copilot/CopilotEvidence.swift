import Foundation

/// One SDK process per search or repair. Each prompt gets a fresh session.
@MainActor final class CopilotEvidence {
    private let rpc: CopilotRPC

    init(directory: URL = CopilotRuntime.sdkDirectory) throws {
        rpc = try CopilotRPC(executable: CopilotRuntime.sdkExecutable(in: directory),
                             arguments: ["--headless", "--no-auto-update", "--stdio", "--log-level", "error"])
    }

    func stop() { rpc.stop() }

    static let accountKey = "extensions.copilot.sdkAccountID"
    private var selectedID: String?

    private func identity() async throws -> String? {
        let saved = UserDefaults.standard.string(forKey: Self.accountKey)
        if let saved {
            let accounts = try await rpc.request("account.list", timeout: .seconds(20)) as? [[String: Any]]
            guard let account = accounts?.first(where: { $0["accountId"] as? String == saved }),
                  account["supportsInference"] as? Bool == true,
                  !["unavailable", "error"].contains(account["health"] as? String ?? ""),
                  let login = account["login"] as? String else { return nil }
            selectedID = saved
            return login
        }
        let auth = try await rpc.request("auth.getStatus", timeout: .seconds(20)) as? [String: Any]
        guard auth?["isAuthenticated"] as? Bool == true else { return nil }
        return auth?["login"] as? String ?? ""
    }

    func accountScope() async throws -> String? {
        guard let login = try await identity() else {
            throw ReferenceFailure("Reconnect GitHub Copilot in Settings → AI.")
        }
        return login.isEmpty ? nil : "copilot/\(CopilotRuntime.sdkVersion)/\(login)"
    }

    func connect(showCode: (String) -> Void) async throws {
        if try await identity() != nil { return }
        let id = try await Self.authenticate(showCode: showCode) { method, params in
            try await self.rpc.request(method, params, timeout: .seconds(300)) as? [String: Any] ?? [:]
        }
        try Task.checkCancellation()
        // The SDK saves a credential without activating it. Select only this account in our sessions.
        let created = try await rpc.request("session.create", Self.configuration(""), timeout: .seconds(30))
        guard let session = (created as? [String: Any])?["sessionId"] as? String else { throw CopilotRPC.Failure.invalidResponse }
        do {
            _ = try await rpc.request("session.account.setActive", ["sessionId": session, "accountId": id])
        } catch {
            await Task { try? await remove(session) }.value
            throw error
        }
        try await remove(session)
        try Task.checkCancellation()
        UserDefaults.standard.set(id, forKey: Self.accountKey)
    }

    static func authenticate(showCode: (String) -> Void,
                             request: @MainActor (String, [String: String]) async throws -> [String: Any]) async throws -> String {
        let flow = try await request("account.authenticate.begin", ["kind": "gitHub", "method": "device-code"])
        guard let id = flow["flowId"] as? String, !id.isEmpty else { throw CopilotRPC.Failure.invalidResponse }
        let params = ["flowId": id]
        let step = try await request("account.authenticate.advance", params)
        guard step["kind"] as? String == "device-code",
              step["verificationUri"] as? String == CopilotExtension.deviceSignInURL.absoluteString,
              let code = step["userCode"] as? String, !code.isEmpty, code.count <= 40 else {
            throw CopilotRPC.Failure.invalidResponse
        }
        try Task.checkCancellation()
        showCode(code)
        let result = try await request("account.authenticate.advance", params)
        guard result["kind"] as? String == "completed", let account = result["account"] as? [String: Any],
              account["kind"] as? String == "gitHub", account["supportsInference"] as? Bool == true,
              let accountID = account["accountId"] as? String, !accountID.isEmpty else {
            throw ReferenceFailure("Couldn’t connect GitHub Copilot. Check GitHub access and try again.")
        }
        return accountID
    }

    static func configuration(_ instructions: String) -> [String: Any] {
        [
            "model": "auto", "enableConfigDiscovery": false,
            "tools": ["availableTools": [String](), "excludedTools": ["builtin:*", "mcp:*", "custom:*"]],
            "permissions": ["mode": "manual", "request": false] as [String: Any],
            "skills": ["enabled": false], "github": ["telemetryEnabled": false],
            "hooks": ["enableRepositoryHooks": false, "enableHostHooks": false],
            "mcp": ["disabledServers": ["github-mcp-server", "github", "playwright"]],
            "state": ["infiniteSessions": ["enabled": false], "enableCrossSessionStore": false] as [String: Any],
            "systemMessage": ["mode": "replace", "content": instructions]
        ]
    }

    func respond(_ prompt: String, instructions: String, task: AIUsage.CopilotTask = .evidence) async throws -> String {
        let usage = AIUsage.shared
        var started: Date?
        let created = try await rpc.request("session.create", Self.configuration(instructions), timeout: .seconds(30))
        guard let id = (created as? [String: Any])?["sessionId"] as? String else { throw CopilotRPC.Failure.invalidResponse }
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        var answer: String?
        rpc.stopped = { continuation.finish(throwing: CopilotRPC.Failure.disconnected) }
        rpc.notification = { method, params in
            guard method == "session.event", params["sessionId"] as? String == id,
                  let event = params["event"] as? [String: Any] else { return }
            let data = event["data"] as? [String: Any]
            switch event["type"] as? String {
            case "assistant.usage":
                if let started, let tokens = AIUsage.Tokens(input: data?["inputTokens"] as? Int, output: data?["outputTokens"] as? Int) {
                    usage.recordCopilot(tokens, task: task, started: started)
                }
            case "assistant.message": answer = data?["content"] as? String
            case "session.idle":
                if let answer, data?["aborted"] as? Bool != true { continuation.yield(answer) }
                continuation.finish()
            case "session.error", "permission.requested", "tool.execution_start":
                continuation.finish(throwing: CopilotRPC.Failure.rejected)
            default: break
            }
        }
        let deadline = Task {
            try await Task.sleep(for: .seconds(120))
            continuation.finish(throwing: CopilotRPC.Failure.timeout)
        }
        defer {
            deadline.cancel()
            rpc.notification = nil
            rpc.stopped = nil
        }
        do {
            if let selectedID {
                _ = try await rpc.request("session.account.setActive", ["sessionId": id, "accountId": selectedID])
            }
            try Task.checkCancellation()
            guard !NetworkAccess.offline, usage.online else { throw ReferenceFailure("Go online to use Copilot.") }
            started = try usage.beginCopilot(task)
            _ = try await rpc.request("session.send", ["sessionId": id, "prompt": prompt])
            var iterator = stream.makeAsyncIterator()
            let reply = try await iterator.next()
            try Task.checkCancellation()
            guard let reply, !reply.isEmpty else { throw CopilotRPC.Failure.invalidResponse }
            try await remove(id)
            return reply
        } catch {
            // Cleanup must run even when the caller stopped the search.
            await Task {
                _ = try? await rpc.request("session.abort", ["sessionId": id], timeout: .seconds(2))
                try? await remove(id)
            }.value
            throw error
        }
    }

    private func remove(_ id: String) async throws {
        _ = try await rpc.request("session.detach", ["sessionId": id], timeout: .seconds(3))
        let result = try await rpc.request("session.delete", ["sessionId": id], timeout: .seconds(3))
        guard (result as? [String: Any])?["success"] as? Bool == true else {
            throw ReferenceFailure("Could not remove the temporary Copilot session.")
        }
    }
}

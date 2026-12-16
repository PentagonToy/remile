import AppKit
import Combine

struct CopilotWordContext {
    let source: String
    let row: Int
    let column: Int
    private let lineBefore: String
    private let leadingContext: String
    private let trailingContext: String
    let prefix: InlineWordCompletion

    init(before: String, after: String, prefix: InlineWordCompletion) {
        let leading = String(before.suffix(InlineWordCompletion.contextBefore))
        let lines = leading.components(separatedBy: "\n")
        lineBefore = lines.last ?? ""
        leadingContext = leading
        trailingContext = String(after.prefix(InlineWordCompletion.contextAfter))
        source = leading + trailingContext
        row = lines.count - 1
        column = lineBefore.utf16.count
        self.prefix = prefix
    }

    /// Convert the server edit range to the suffix the editor can accept.
    func suffix(from item: [String: Any], latex: Bool = false) -> (text: String, acceptedLength: Int, partial: Bool)? {
        guard let insertion = item["insertText"] as? String,
              let range = item["range"] as? [String: [String: Int]],
              let start = range["start"], let end = range["end"],
              start["line"] == row, end["line"] == row,
              let endColumn = end["character"], endColumn >= column,
              let offset = start["character"], (0...column).contains(offset) else { return nil }
        let line = lineBefore as NSString
        let matched = line.substring(from: offset)
        guard insertion.hasPrefix(matched) else { return nil }
        let trailingLine = trailingContext.prefix(while: { !$0.isNewline })
        let covered = endColumn - column
        let encoded = trailingLine.utf16
        guard let tailEnd = encoded.index(encoded.startIndex, offsetBy: covered, limitedBy: encoded.endIndex),
              let safeEnd = String.Index(tailEnd, within: trailingLine) else { return nil }
        let preserved = trailingLine[..<safeEnd]
        let inserted = insertion.dropFirst(matched.count)
        guard inserted.hasSuffix(preserved) else { return nil }
        let addition = inserted.dropLast(preserved.count)
        guard let text = prefix.proseSuffix(from: prefix.prefix + addition, before: leadingContext, after: trailingContext,
                                            latex: latex) else { return nil }
        return (text, matched.utf16.count + text.utf16.count, addition != text || covered > 0)
    }
}

@MainActor final class CopilotExtension: ObservableObject {
    static let shared = CopilotExtension()
    static let activationPreference = "extensions.copilot.enabled"
    static let preference = "extensions.copilot.inlineCompletion"

    enum Status: Equatable { case idle, signedOut, ready }
    struct Proposal {
        let text: String
        let accepted: @MainActor (Int) -> Void
    }

    @Published private(set) var status = Status.idle
    @Published private(set) var deviceCode: String?
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    private static let deviceSignInURL = URL(string: "https://github.com/login/device")!
    private var authorising = false
    private var rpc: CopilotRPC?
    private var connecting: Task<CopilotRPC, any Error>?
    private var documentURI: String?
    private var version = 0
    private var offlineObserver: Any?
    private var pathObserver: AnyCancellable?
    private var cooldown: Date = .distantPast
    private let executable: URL
    private let defaults: UserDefaults

    init(executable: URL = CopilotRuntime.executable, defaults: UserDefaults = .standard) {
        self.executable = executable
        self.defaults = defaults
        offlineObserver = NotificationCenter.default.addObserver(forName: NetworkAccessGate.changed,
            object: NetworkAccess.gate, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if NetworkAccess.offline { self?.stop() } }
        }
        pathObserver = AIUsage.shared.$online.removeDuplicates().sink { [weak self] online in
            if !online { self?.stop() }
        }
    }

    deinit { if let offlineObserver { NotificationCenter.default.removeObserver(offlineObserver) } }

    static var enabled: Bool { isEnabled(in: .standard) }
    static var networkAvailable: Bool { AIUsage.shared.online && !NetworkAccess.offline }
    static var canComplete: Bool { enabled && networkAvailable }

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: activationPreference) && defaults.bool(forKey: preference)
    }
    private var runtimeInstalled: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }

    private func connect() async throws -> CopilotRPC {
        if let connecting { return try await connecting.value }
        if let rpc { return rpc }
        let task = Task { @MainActor in
            try NetworkAccess.requireOnline()
            let client = try CopilotRPC(executable: executable)
            self.rpc = client
            client.stopped = { [weak self, weak client] in
                guard let self, self.rpc === client else { return }
                self.rpc = nil
                self.documentURI = nil
                self.status = .idle
            }
            client.notification = { [weak self, weak client] method, params in
                guard let self, self.rpc === client else { return }
                if method == "didChangeStatus", params["kind"] as? String == "Normal", self.authorising {
                    Task { @MainActor in
                        guard let client, self.rpc === client, self.authorising else { return }
                        try? await self.refreshStatus(client)
                        if self.rpc === client, self.authorising, self.status == .ready { self.enableAfterSignIn() }
                    }
                }
            }
            client.serverRequest = { [weak self] method, params in
                switch method {
                case "workspace/configuration":
                    let count = (params["items"] as? [Any])?.count ?? 0
                    return Array(repeating: NSNull(), count: count)
                case "workspace/workspaceFolders": return []
                case "window/showDocument":
                    guard self?.deviceCode != nil, let raw = params["uri"] as? String, let url = URL(string: raw),
                          url == Self.deviceSignInURL else {
                        return ["success": false]
                    }
                    return ["success": NSWorkspace.shared.open(url)]
                case "window/showMessageRequest":
                    if let message = params["message"] as? String {
                        self?.message = String(message.prefix(300))
                    }
                    return NSNull()
                default: return nil
                }
            }
            do {
                _ = try await client.request("initialize", [
                    "processId": ProcessInfo.processInfo.processIdentifier,
                    "rootUri": NSNull(), "workspaceFolders": [],
                    "capabilities": ["window": ["showDocument": ["support": true]]],
                    "initializationOptions": [
                        "editorInfo": ["name": "remile", "version": "0.3"],
                        "editorPluginInfo": ["name": "remile Copilot", "version": "1.0"]
                    ]
                ])
                client.notify("initialized")
                client.notify("workspace/didChangeConfiguration", ["settings": ["telemetry": ["telemetryLevel": "off"]]])
                try await refreshStatus(client)
                return client
            } catch {
                client.stop()
                throw error
            }
        }
        connecting = task
        defer { connecting = nil }
        return try await task.value
    }

    private func refreshStatus(_ client: CopilotRPC) async throws {
        let result = try await client.request("checkStatus") as? [String: Any]
        guard rpc === client else { return }
        let state = result?["status"] as? String
        status = ["OK", "AlreadySignedIn"].contains(state) ? .ready : .signedOut
    }

    func signIn() async {
        guard !busy else { return }
        busy = true
        message = nil
        let retrying = deviceCode != nil
        deviceCode = nil
        authorising = false
        defer { busy = false }
        do {
            try await CopilotRuntime.install(at: executable)
            try Task.checkCancellation()
            let client = try await connect()
            if retrying { try await refreshStatus(client) }
            try Task.checkCancellation()
            if status == .ready {
                enableAfterSignIn()
                return
            }
            let response = try await client.request("signIn") as? [String: Any]
            try Task.checkCancellation()
            guard let code = response?["userCode"] as? String, !code.isEmpty, code.count <= 40,
                  let command = response?["command"] as? [String: Any],
                  command["command"] as? String == "github.copilot.finishDeviceFlow" else {
                try await refreshStatus(client)
                if status == .ready { enableAfterSignIn(); return }
                throw CopilotRPC.Failure.invalidResponse
            }
            deviceCode = code
            authorising = true
            copyDeviceCode(code)
            _ = try await client.request("workspace/executeCommand", command, timeout: .seconds(120))
            try await refreshStatus(client)
            try Task.checkCancellation()
            if rpc === client, status == .ready { enableAfterSignIn() }
        } catch is CancellationError {
            stop()
        } catch {
            if status != .ready {
                message = deviceCode == nil ? error.localizedDescription : "Finish connecting on GitHub, then select Try again."
            }
        }
    }

    private func copyDeviceCode(_ code: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
    }

    func reopenDeviceSignIn() {
        guard let deviceCode else { return }
        copyDeviceCode(deviceCode)
        NSWorkspace.shared.open(Self.deviceSignInURL)
    }

    func checkConnection() async {
        guard !busy, runtimeInstalled else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let client = try await connect()
            try await refreshStatus(client)
            if status == .ready, authorising {
                enableAfterSignIn()
            }
        } catch { message = error.localizedDescription }
    }

    func signOut() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        defaults.set(false, forKey: Self.preference)
        defaults.set(false, forKey: Self.activationPreference)
        do {
            let client = try await connect()
            _ = try await client.request("signOut")
            stop()
            message = nil
        } catch { message = error.localizedDescription }
    }

    func stop() {
        connecting?.cancel()
        rpc?.stop()
        cooldown = .distantPast
        deviceCode = nil
        authorising = false
    }

    private func enableAfterSignIn() {
        deviceCode = nil
        authorising = false
        message = nil
        defaults.set(true, forKey: EditorAssistance.inlinePreference)
        defaults.set(true, forKey: Self.activationPreference)
        defaults.set(true, forKey: Self.preference)
    }

    func setActivated(_ active: Bool) {
        defaults.set(active, forKey: Self.activationPreference)
        if !active { stop() }
    }

    func toggleCompletion() {
        guard defaults.bool(forKey: Self.activationPreference) else { return }
        let enabled = !defaults.bool(forKey: Self.preference)
        defaults.set(enabled, forKey: Self.preference)
        if enabled { defaults.set(true, forKey: EditorAssistance.inlinePreference) }
        else { stop() }
    }

    func closeDocument(file: URL?, latex: Bool) {
        let uri = documentIdentifier(file, latex: latex)
        guard documentURI == uri else { return }
        rpc?.notify("textDocument/didClose", ["textDocument": ["uri": uri]])
        documentURI = nil
        version += 1
    }

    private func documentIdentifier(_ file: URL?, latex: Bool) -> String {
        let fallback = latex ? "untitled.tex" : "untitled.md"
        return (file ?? FileManager.default.temporaryDirectory.appendingPathComponent("remile-copilot/\(fallback)")).absoluteString
    }

    func complete(_ context: CopilotWordContext, file: URL?, latex: Bool) async -> Proposal? {
        guard Self.isEnabled(in: defaults), Self.networkAvailable, runtimeInstalled, Date() >= cooldown else { return nil }
        do {
            let client = try await connect()
            try Task.checkCancellation()
            guard Self.isEnabled(in: defaults), Self.networkAvailable, status == .ready, rpc === client else { return nil }
            let language = latex ? "latex" : "markdown"
            let uri = documentIdentifier(file, latex: latex)
            version += 1
            if documentURI != uri {
                if let documentURI { client.notify("textDocument/didClose", ["textDocument": ["uri": documentURI]]) }
                client.notify("textDocument/didOpen", ["textDocument": [
                    "uri": uri, "languageId": language, "version": version, "text": context.source
                ]])
                client.notify("textDocument/didFocus", ["textDocument": ["uri": uri]])
                documentURI = uri
            } else {
                client.notify("textDocument/didChange", ["textDocument": ["uri": uri, "version": version],
                    "contentChanges": [["text": context.source]]])
            }
            let current = version
            let response = try await client.request("textDocument/inlineCompletion", [
                "textDocument": ["uri": uri, "version": current],
                "position": ["line": context.row, "character": context.column],
                "context": ["triggerKind": 2],
                "formattingOptions": ["tabSize": 4, "insertSpaces": true]
            ], timeout: .seconds(3)) as? [String: Any]
            try Task.checkCancellation()
            guard Self.isEnabled(in: defaults), Self.networkAvailable, rpc === client, version == current,
                  let items = response?["items"] as? [[String: Any]] else { return nil }
            for item in items {
                guard let result = context.suffix(from: item, latex: latex) else { continue }
                client.notify("textDocument/didShowCompletion", ["item": item])
                let length = result.text.utf16.count
                return Proposal(text: result.text) { [weak self, weak client] accepted in
                    guard let self, let client, self.rpc === client, Self.isEnabled(in: self.defaults), Self.networkAvailable else { return }
                    if result.partial || accepted < length {
                        client.notify("textDocument/didPartiallyAcceptCompletion",
                                      ["item": item, "acceptedLength": result.acceptedLength - length + accepted])
                    } else if let command = item["command"] as? [String: Any],
                              command["command"] as? String == "github.copilot.didAcceptCompletionItem" {
                        Task { _ = try? await client.request("workspace/executeCommand", command) }
                    }
                }
            }
        } catch is CancellationError {} catch {
            if !Task.isCancelled, Self.networkAvailable { cooldown = Date().addingTimeInterval(2) }
        }
        return nil
    }
}

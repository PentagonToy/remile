import AppKit
import Combine

struct CopilotCompletionContext {
    let source: String
    let row: Int
    let column: Int
    let prefix: InlineWordCompletion?
    private let cursor: Int
    private let allowsCode: Bool
    private let lineEnding: String

    init(before: String, after: String, prefix: InlineWordCompletion) {
        self.init(before: String(before.suffix(InlineWordCompletion.contextBefore)),
                  after: String(after.prefix(InlineWordCompletion.contextAfter)),
                  prefix: prefix, allowsCode: false, lineEnding: "\n")
    }

    init?(latex source: String, cursor: Int, prefix: InlineWordCompletion?, allowsCode: Bool = false) {
        guard allowsCode || prefix != nil, cursor >= 0,
              let point = Range(NSRange(location: cursor, length: 0), in: source)?.lowerBound else { return nil }
        // Positions and edit checks must refer to the same excerpt sent to the server.
        let before = String(source[..<point].suffix(4_000))
        let after = String(source[point...].prefix(1_000))
        let lineEnding = before.contains("\r\n") || after.contains("\r\n") ? "\r\n"
            : before.contains("\r") || after.contains("\r") ? "\r" : "\n"
        self.init(before: before, after: after,
                  prefix: prefix, allowsCode: allowsCode, lineEnding: lineEnding)
    }

    private init(before: String, after: String, prefix: InlineWordCompletion?, allowsCode: Bool, lineEnding: String) {
        let leading = Self.normaliseNewlines(before)
        source = leading + Self.normaliseNewlines(after)
        cursor = leading.utf16.count
        row = leading.utf16.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
        column = leading.utf16.reversed().prefix(while: { $0 != 10 }).count
        self.prefix = prefix
        self.allowsCode = allowsCode
        self.lineEnding = lineEnding
    }

    // Keep an existing math closer on the next line in the request only. The
    // language server can otherwise suppress the suggestion before inference.
    private var mathCloser: String? {
        guard allowsCode, let index = Range(NSRange(location: cursor, length: 0), in: source)?.lowerBound,
              let closer = ["$$", "$", "\\)", "\\]"].first(where: { source[index...].hasPrefix($0) }),
              TeXMathEditing.isInMath(source as NSString, caret: cursor) else { return nil }
        return closer
    }

    var requestSource: String {
        guard cursor < source.utf16.count,
              let index = Range(NSRange(location: cursor, length: 0), in: source)?.lowerBound,
              !source[index].isNewline else { return source }
        let tail = source[index...]
        if allowsCode {
            return mathCloser == nil ? source : source[..<index] + "\n" + tail
        }
        let line = tail.prefix(while: { !$0.isNewline })
        if line.allSatisfy({ ")]”’.,;:!?".contains($0) || $0.isWhitespace }) {
            return String(source[..<index] + tail.dropFirst(line.count))
        }
        return source[..<index] + "\n" + tail
    }

    private static let setupCommand = #"^[ \t]*\\(?:documentclass|LoadClass|usepackage|RequirePackage|(?:new|renew|provide)(?:command|environment|theorem)|newacro(?:plural)?|acrodef(?:plural)?|Declare[A-Za-z]+|(?:e|g|x)?def|let|(?:new|set|addto)length|(?:new|set|addto)counter|hypersetup|geometry|usetikzlibrary|tikzset|pgfplotsset|bibliographystyle)\*?(?![A-Za-z@])"#
    private static let setupLine = try! NSRegularExpression(pattern: setupCommand)
    private static let openSetupArgument = try! NSRegularExpression(
        pattern: "(?m)" + setupCommand + #"(?:[ \t]*(?:\[[^\[\]]*\]|\{[^{}]*\}))*[ \t]*(?:\[[^\[\]]*|\{[^{}]*)\z"#
    )

    static func isLaTeXCode(before: String, file: URL?) -> Bool {
        if let file, ["sty", "cls", "cfg", "def"].contains(file.pathExtension.lowercased()) { return true }
        let text = before as NSString
        if TeXMathEditing.isInMath(text, caret: text.length) { return true }
        let lines = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let current = lines.last ?? ""
        // On a fresh line after a declaration, Copilot can suggest the next declaration.
        let command = current.allSatisfy(\.isWhitespace)
            ? lines.dropLast().last(where: { !$0.allSatisfy(\.isWhitespace) }) ?? "" : current
        let line = String(command)
        return setupLine.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil ||
            openSetupArgument.firstMatch(in: before, range: NSRange(location: 0, length: text.length)) != nil
    }

    private static func normaliseNewlines(_ text: String) -> String {
        guard text.utf8.contains(13) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Keep the text on both sides of the caret even if Copilot's edit range covers it.
    func suffix(from item: [String: Any], latex: Bool = false) -> (text: String, acceptedLength: Int, partial: Bool, atomic: Bool)? {
        guard let response = item["insertText"] as? String,
              let range = item["range"] as? [String: [String: Int]],
              let start = range["start"], let end = range["end"],
              let startRow = start["line"], let endRow = end["line"],
              let startColumn = start["character"], let endColumn = end["character"],
              allowsCode || (startRow == row && endRow == row) else { return nil }
        // A server range beyond the virtual line break has no direct source offset.
        let closer = mathCloser
        if closer != nil, endRow != row || endColumn != column { return nil }
        let document = source as NSString
        func offset(_ line: Int, _ column: Int) -> Int? {
            guard line >= 0, column >= 0 else { return nil }
            let start: Int
            if line == row {
                start = cursor - self.column
            } else {
                var current = 0, location = 0
                for unit in source.utf16 {
                    if current == line { break }
                    location += 1
                    if unit == 10 { current += 1 }
                }
                guard current == line else { return nil }
                start = location
            }
            let newline = document.range(of: "\n", range: NSRange(location: start, length: document.length - start))
            let end = newline.location == NSNotFound ? document.length : newline.location
            return column <= end - start ? start + column : nil
        }
        guard let first = offset(startRow, startColumn), let last = offset(endRow, endColumn),
              first <= cursor, cursor <= last,
              let left = Range(NSRange(location: first, length: cursor - first), in: source),
              let right = Range(NSRange(location: cursor, length: last - cursor), in: source) else { return nil }
        let insertion = Self.normaliseNewlines(response)
        let matched = source[left].utf16
        let preserved = source[right].utf16
        let units = insertion.utf16
        guard matched.count + preserved.count <= units.count,
              units.starts(with: matched), units.suffix(preserved.count).elementsEqual(preserved),
              let added = Range(NSRange(location: matched.count, length: units.count - matched.count - preserved.count),
                                in: insertion) else { return nil }
        let addition = insertion[added]
        let before = source[..<left.upperBound], after = source[right.lowerBound...]
        if allowsCode {
            var code = removingRepeatedClosingBraces(addition, before: before, after: after)
            if let closer {
                if code.hasSuffix(closer), !code.dropLast(closer.count).hasSuffix("\\") {
                    code.removeLast(closer.count)
                }
                guard !code.contains(closer) else { return nil }
                if closer == "$" || closer == "\\(" {
                    guard !code.contains("\n") else { return nil }
                }
            }
            guard code.utf16.count <= 65_536, !code.allSatisfy(\.isWhitespace),
                  code.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\t" }),
                  code.unicodeScalars.allSatisfy({ $0.value != 0xfffc }) else { return nil }
            if TeXMathEditing.isInMath(document, caret: cursor), !Self.isMathCompatible(code, after: String(before)) { return nil }
            let text = code.replacingOccurrences(of: "\n", with: lineEnding)
            return (text, matched.count + code.utf16.count, addition != code || !preserved.isEmpty, true)
        }
        guard let prefix, let text = prefix.proseSuffix(from: prefix.prefix + addition,
            before: String(before.suffix(InlineWordCompletion.contextBefore)),
            after: String(after.prefix(InlineWordCompletion.contextAfter)), latex: latex)
        else { return nil }
        var suggestion = text
        if let next = after.first, next.isLetter {
            // Only split a joined word when the server explicitly supplies the separator.
            let followingWord = after.prefix(while: InlineWordCompletion.isWordCharacter)
            guard addition.hasPrefix(text + " "),
                  let separated = prefix.separatingInsertion(text, from: after) else { return nil }
            let predictedNext = addition.dropFirst(text.count + 1).prefix(while: InlineWordCompletion.isWordCharacter)
            guard predictedNext.isEmpty || predictedNext.lowercased() == followingWord.lowercased() else { return nil }
            suggestion = separated
        }
        return (suggestion, matched.count + suggestion.utf16.count, addition != suggestion || !preserved.isEmpty, false)
    }

    private static func isMathCompatible(_ suggestion: String, after leading: String) -> Bool {
        // Check the context at each match: a completion can close maths or enter \text{}.
        let candidate = (leading + suggestion) as NSString
        let start = (leading as NSString).length
        let patterns = [#"\\(?:item|emph|ac|acs|acl|acp|section|paragraph)\b"#,
                        #"\b[A-Za-z]{3,}\s+[A-Za-z]{2,}\s+[A-Za-z]{2,}\b"#]
        let range = NSRange(location: 0, length: (suggestion as NSString).length)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: suggestion, range: range) {
                let position = start + match.range.location
                if TeXMathEditing.isInMath(candidate, caret: position) && !TeXMathEditing.allowsProse(in: candidate, caret: position) {
                    return false
                }
            }
        }
        return true
    }

    private static let braces = try! NSRegularExpression(pattern: #"\\[^\n]|%[^\n]*|[{}]"#)

    private func removingRepeatedClosingBraces(_ addition: Substring, before: Substring, after: Substring) -> String {
        guard before.last != "\\", after.first == "}", addition.last == "}" else { return String(addition) }
        let text = String(addition)
        let units = text as NSString
        var depth = 0, unmatched = 0, end = 0
        Self.braces.enumerateMatches(in: text, range: NSRange(location: 0, length: units.length)) { match, _, _ in
            guard let match else { return }
            if match.range.location != end { unmatched = 0 }
            end = NSMaxRange(match.range)
            switch units.substring(with: match.range) {
            case "{": depth += 1; unmatched = 0
            case "}" where depth > 0: depth -= 1; unmatched = 0
            case "}": unmatched += 1
            default: unmatched = 0
            }
        }
        return String(addition.dropLast(min(unmatched, after.prefix(while: { $0 == "}" }).count)))
    }
}

struct CopilotFeatures: OptionSet, Sendable {
    let rawValue: Int
    static let completion = Self(rawValue: 1)
    static let evidence = Self(rawValue: 2)
    static let both: Self = [.completion, .evidence]
    static let key = "extensions.copilot.features"

    static func configured(in defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.object(forKey: key) as? Int ?? both.rawValue)
    }

    @MainActor static func usesRepair(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: CopilotExtension.activationPreference) &&
        configured(in: defaults).contains(.evidence) &&
        defaults.string(forKey: TeXRepairProvider.preference) == TeXRepairProvider.copilot.rawValue
    }

    @MainActor static func usesEvidence(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: CopilotExtension.activationPreference) &&
        configured(in: defaults).contains(.evidence) && defaults.bool(forKey: CopilotExtension.evidencePreference)
    }
}

@MainActor final class CopilotExtension: ObservableObject {
    static let shared = CopilotExtension()
    static let activationPreference = "extensions.copilot.enabled"
    static let preference = "extensions.copilot.inlineCompletion"
    private static let setupPreference = "extensions.copilot.setupComplete"

    enum Status: Equatable { case idle, signedOut, ready }
    struct Proposal {
        let text: String
        let accepted: @MainActor (Int) -> Void
        var atomic = false
    }

    @Published private(set) var status = Status.idle
    @Published private(set) var deviceCode: String?
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    static let deviceSignInURL = URL(string: "https://github.com/login/device")!
    static let evidencePreference = "extensions.copilot.evidence"
    @Published private(set) var setupProgress = "Connecting to GitHub…"
    private var setupClient: CopilotEvidence?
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
        defaults.bool(forKey: activationPreference) && CopilotFeatures.configured(in: defaults).contains(.completion) && defaults.bool(forKey: preference)
    }

    static func canReactivate(in defaults: UserDefaults = .standard) -> Bool {
        let features = CopilotFeatures.configured(in: defaults)
        guard !features.isEmpty else { return false }
        if defaults.bool(forKey: setupPreference) { return true }
        // Existing connections predate the setup flag.
        return (features.contains(.completion) && defaults.bool(forKey: preference)) ||
            (features.contains(.evidence) && defaults.string(forKey: CopilotEvidence.accountKey)?.isEmpty == false)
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

    func signIn(_ features: CopilotFeatures) async {
        guard !busy, !features.isEmpty else { return }
        busy = true
        message = nil
        setupProgress = !features.contains(.completion) || runtimeInstalled ? "Connecting to GitHub…" : "Downloading Copilot for word completion…"
        defer { busy = false; deviceCode = nil }
        do {
            if features.contains(.completion) { try await connectCompletion() }
            if features.contains(.evidence) { try await connectEvidence() }
            try Task.checkCancellation()
            try NetworkAccess.requireOnline()
            guard !features.contains(.completion) || status == .ready else { throw CopilotRPC.Failure.disconnected }
            apply(features)
            defaults.set(true, forKey: Self.setupPreference)
            message = nil
        } catch is CancellationError {
            stop()
        } catch {
            if !Self.isEnabled(in: defaults) { rpc?.stop() }
            message = error.localizedDescription
        }
    }

    func apply(_ features: CopilotFeatures) {
        guard !features.isEmpty else { return }
        let adding = !defaults.bool(forKey: Self.activationPreference) || !CopilotFeatures.configured(in: defaults).contains(.completion)
        defaults.set(features.rawValue, forKey: CopilotFeatures.key)
        if !features.contains(.completion) {
            defaults.set(false, forKey: Self.preference)
            rpc?.stop()
        } else if adding {
            defaults.set(true, forKey: Self.preference)
        }
        if !features.contains(.evidence) {
            clearSDKSelections()
        }
        setActivated(true)
    }

    private func connectCompletion() async throws {
        try await CopilotRuntime.install(at: executable)
        try Task.checkCancellation()
        setupProgress = "Connecting word completion…"
        let client = try await connect()
        try await refreshStatus(client)
        if status != .ready {
            let response = try await client.request("signIn") as? [String: Any]
            try Task.checkCancellation()
            if let code = response?["userCode"] as? String, !code.isEmpty, code.count <= 40,
               let command = response?["command"] as? [String: Any],
               command["command"] as? String == "github.copilot.finishDeviceFlow" {
                deviceCode = code
                copyDeviceCode(code)
                _ = try await client.request("workspace/executeCommand", command, timeout: .seconds(120))
                deviceCode = nil
            }
            try await refreshStatus(client)
        }
        guard rpc === client, status == .ready else { throw CopilotRPC.Failure.rejected }
    }

    private func connectEvidence() async throws {
        setupProgress = "Downloading the Copilot SDK…"
        try await CopilotRuntime.installSDK()
        try Task.checkCancellation()
        setupProgress = "Connecting the Copilot SDK…"
        let sdk = try CopilotEvidence()
        setupClient = sdk
        defer { sdk.stop(); setupClient = nil }
        try await sdk.connect { code in
            self.deviceCode = code
            self.reopenDeviceSignIn()
        }
        try Task.checkCancellation()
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
        } catch { message = error.localizedDescription }
    }

    func signOut() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        defaults.set(false, forKey: Self.preference)
        defaults.removeObject(forKey: CopilotEvidence.accountKey)
        defaults.removeObject(forKey: Self.setupPreference)
        setActivated(false)
        guard runtimeInstalled else { message = nil; return }
        do {
            let client = try await connect()
            _ = try await client.request("signOut")
            stop()
            message = nil
        } catch { message = error.localizedDescription }
    }

    func stop() {
        setupClient?.stop()
        connecting?.cancel()
        rpc?.stop()
        cooldown = .distantPast
        deviceCode = nil
    }

    func setActivated(_ active: Bool) {
        defaults.set(active, forKey: Self.activationPreference)
        if !active {
            clearSDKSelections()
            stop()
        }
    }

    private func clearSDKSelections() {
        if defaults.string(forKey: TeXRepairProvider.preference) == TeXRepairProvider.copilot.rawValue {
            defaults.set(TeXRepairProvider.manual.rawValue, forKey: TeXRepairProvider.preference)
        }
        if defaults.bool(forKey: Self.evidencePreference) {
            defaults.set(false, forKey: AIConfiguration.evidencePreference)
        }
        defaults.set(false, forKey: Self.evidencePreference)
    }

    func selectCompletion(copilot enabled: Bool) {
        guard defaults.bool(forKey: Self.activationPreference), CopilotFeatures.configured(in: defaults).contains(.completion) else { return }
        defaults.set(enabled, forKey: Self.preference)
        if !enabled { stop() }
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

    func complete(_ context: CopilotCompletionContext, file: URL?, latex: Bool) async -> Proposal? {
        guard Self.isEnabled(in: defaults), Self.networkAvailable, runtimeInstalled, Date() >= cooldown else { return nil }
        do {
            let client = try await connect()
            try Task.checkCancellation()
            guard Self.isEnabled(in: defaults), Self.networkAvailable, status == .ready, rpc === client else { return nil }
            let language = latex ? "latex" : "markdown"
            let uri = documentIdentifier(file, latex: latex)
            let requestSource = context.requestSource
            version += 1
            if documentURI != uri {
                if let documentURI { client.notify("textDocument/didClose", ["textDocument": ["uri": documentURI]]) }
                client.notify("textDocument/didOpen", ["textDocument": [
                    "uri": uri, "languageId": language, "version": version, "text": requestSource
                ]])
                client.notify("textDocument/didFocus", ["textDocument": ["uri": uri]])
                documentURI = uri
            } else {
                client.notify("textDocument/didChange", ["textDocument": ["uri": uri, "version": version],
                    "contentChanges": [["text": requestSource]]])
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
                return Proposal(text: result.text, accepted: { [weak self, weak client] accepted in
                    guard let self, let client, self.rpc === client, Self.isEnabled(in: self.defaults), Self.networkAvailable else { return }
                    if result.partial || accepted < length {
                        client.notify("textDocument/didPartiallyAcceptCompletion",
                                      ["item": item, "acceptedLength": accepted == length ? result.acceptedLength : result.acceptedLength - length + accepted])
                    } else if let command = item["command"] as? [String: Any],
                              command["command"] as? String == "github.copilot.didAcceptCompletionItem" {
                        Task { _ = try? await client.request("workspace/executeCommand", command) }
                    }
                }, atomic: result.atomic)
            }
        } catch is CancellationError {} catch {
            if !Task.isCancelled, Self.networkAvailable { cooldown = Date().addingTimeInterval(2) }
        }
        return nil
    }
}

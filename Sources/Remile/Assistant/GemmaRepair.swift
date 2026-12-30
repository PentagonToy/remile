import Foundation
import Security
import SwiftUI

enum TeXRepairProvider: String, CaseIterable {
    static let preference = "assistant.latexRepairProvider"
    case manual = "Manual", gemma = "Gemma 4", chatGPT = "ChatGPT"
}

@MainActor final class GemmaRepair: ObservableObject {
    static let shared = GemmaRepair()
    static let model = "@cf/google/gemma-4-26b-a4b-it"
    static let modelName = "Gemma 4 26B A4B"
    private static let savedKey = "gemma.workersConnectionSaved"
    private static let quotaKey = "gemma.workersQuotaUntil"
    private static let keychainQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.remile.app.workers-ai",
        kSecAttrAccount as String: "latex-repair"
    ]

    @Published private(set) var saved = UserDefaults.standard.bool(forKey: GemmaRepair.savedKey)
    @Published private(set) var busy = false
    @Published private(set) var quotaUntil = UserDefaults.standard.object(forKey: GemmaRepair.quotaKey) as? Date

    private struct Credentials: Codable {
        let account: String
        let token: String
    }

    var quotaMessage: String? {
        guard let quotaUntil, quotaUntil > Date() else { return nil }
        return "Cloudflare's daily limit was reached. Try again after \(quotaUntil.formatted(date: .omitted, time: .shortened))."
    }

    func save(account: String, token: String) throws {
        let account = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard account.utf8.count == 32, account.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw Failure("Enter the 32-character Cloudflare Account ID.")
        }
        guard !token.isEmpty, token.utf8.count <= 512,
              token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Failure("Enter a Cloudflare Workers AI API token.")
        }
        let data = try JSONEncoder().encode(Credentials(account: account, token: token))
        guard KeychainAccess.store(data, matching: Self.keychainQuery,
                                   attributes: [kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) == errSecSuccess else {
            throw Failure("Could not save the Workers AI connection in Keychain.")
        }
        UserDefaults.standard.set(true, forKey: Self.savedKey)
        saved = true
    }

    func disconnect() throws {
        let status = KeychainAccess.remove(matching: Self.keychainQuery)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Failure("Could not remove the Workers AI connection from Keychain.")
        }
        UserDefaults.standard.removeObject(forKey: Self.savedKey)
        saved = false
    }

    func suggest(_ evidence: String, source: String, checkSource: @MainActor () throws -> Void) async throws -> (edit: ChatGPTEdit?, nextStep: String?) {
        guard !busy else { throw Failure("Gemma 4 is checking another error.") }
        busy = true
        defer { busy = false }
        return try await Self.validatedSuggestion(source: source, checkSource: checkSource) { limit in
            try await respond(evidence, limit: limit)
        }
    }

    static func validatedSuggestion(source: String, checkSource: @MainActor () throws -> Void = {},
                                    respond: (Int) async throws -> String) async throws -> (edit: ChatGPTEdit?, nextStep: String?) {
        @MainActor func attempt() async throws -> (edit: ChatGPTEdit?, nextStep: String?) {
            try Task.checkCancellation()
            try checkSource()
            let reply = try await respond(2048)
            try Task.checkCancellation()
            try checkSource()
            guard let parsed = try? ChatGPTEdit.parseRepair(reply, source: source),
                  parsed.edit != nil || parsed.nextStep != nil else {
                throw IncompleteSuggestion(message: "Gemma 4 returned a suggestion that could not be applied.")
            }
            return parsed
        }
        do { return try await attempt() }
        catch is IncompleteSuggestion { return try await attempt() }
    }

    private func respond(_ evidence: String, limit: Int) async throws -> String {
        if let quotaMessage { throw Failure(quotaMessage) }
        try NetworkAccess.requireOnline()
        let query = Self.keychainQuery.merging([kSecReturnData as String: true]) { _, new in new }
        guard let data = KeychainAccess.data(matching: query, interactive: true),
              let credentials = try? JSONDecoder().decode(Credentials.self, from: data) else {
            throw Failure("Connect Cloudflare Workers AI in AI settings.")
        }
        var request = URLRequest(url: URL(string: "https://api.cloudflare.com/client/v4/accounts/\(credentials.account)/ai/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + credentials.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": Self.model,
            "messages": [
                ["role": "system", "content": AssistantPrompts.latexRepair],
                ["role": "user", "content": evidence]
            ],
            "max_completion_tokens": limit,
            "temperature": 0.1
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration, delegate: NetworkAccess.NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let lease = try NetworkAccess.gate.watch(session)
        defer { NetworkAccess.gate.release(lease) }
        let usage = AIUsage.shared
        let started = usage.beginWorkersAI()
        let (body, response) = try await session.data(for: request)
        try Task.checkCancellation()
        try NetworkAccess.requireOnline()
        do {
            return try Self.repairText(in: body, status: (response as? HTTPURLResponse)?.statusCode ?? 0) { tokens in
                usage.finishWorkersAI(started: started, tokens: tokens)
            }
        } catch is QuotaExhausted {
            let tomorrow = Date(timeIntervalSince1970: (floor(Date().timeIntervalSince1970 / 86_400) + 1) * 86_400)
            quotaUntil = tomorrow
            UserDefaults.standard.set(tomorrow, forKey: Self.quotaKey)
            throw Failure(quotaMessage ?? "Cloudflare's daily limit was reached.")
        }
    }

    nonisolated static func repairText(in data: Data, status: Int,
                                       reportUsage: (AIUsage.Tokens) -> Void = { _ in }) throws -> String {
        let response = try? JSONDecoder().decode(Response.self, from: data)
        if status == 429, response?.hasDailyLimit == true {
            throw QuotaExhausted()
        }
        switch status {
        case 401, 403: throw Failure("Check the Cloudflare Account ID, API token and Workers AI permissions.")
        case 429: throw Failure("Cloudflare is busy. Try again shortly.")
        case 200: break
        default: throw Failure("Cloudflare could not complete the request. Try again.")
        }
        if let tokens = response?.tokens { reportUsage(tokens) }
        if response?.choices?.first?.finishReason == "length" {
            throw OutputLimit()
        }
        guard let text = response?.choices?.first?.message.content, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw IncompleteSuggestion(message: "Gemma 4 did not return a complete suggestion.")
        }
        return text
    }

    private struct Response: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let finishReason: String?
            let message: Message
            enum CodingKeys: String, CodingKey { case finishReason = "finish_reason", message }
        }
        struct ServiceError: Decodable {
            let code: String?
            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                code = (try? values.decode(String.self, forKey: .code)) ??
                    (try? values.decode(Int.self, forKey: .code)).map(String.init)
            }
            private enum CodingKeys: String, CodingKey { case code }
        }
        private struct Usage: Decodable {
            let input: Int?
            let output: Int?
            private enum CodingKeys: String, CodingKey {
                case input = "prompt_tokens", output = "completion_tokens"
            }
        }
        private enum CodingKeys: String, CodingKey { case choices, error, errors, usage }

        let choices: [Choice]?
        let error: ServiceError?
        let errors: [ServiceError]?
        let tokens: AIUsage.Tokens?

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            choices = try? values.decode([Choice].self, forKey: .choices)
            error = try? values.decode(ServiceError.self, forKey: .error)
            errors = try? values.decode([ServiceError].self, forKey: .errors)
            let usage = try? values.decode(Usage.self, forKey: .usage)
            tokens = AIUsage.Tokens(input: usage?.input, output: usage?.output)
        }

        var hasDailyLimit: Bool { error?.code == "3036" || errors?.contains { $0.code == "3036" } == true }
    }
    struct QuotaExhausted: Error {}
    struct OutputLimit: LocalizedError {
        var errorDescription: String? { "Gemma 4 reached the output limit before finishing the suggestion." }
    }
    struct IncompleteSuggestion: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }
}

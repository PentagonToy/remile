import Foundation

@MainActor enum WritingProofreading {
    static var provider: String { UserDefaults.standard.string(forKey: "assistant.provider") ?? "Apple Intelligence" }
    static var enabled: Bool { provider != "Off" && AIConfiguration.writingEnabled && (UserDefaults.standard.object(forKey: "chatgpt.grammar") as? Bool ?? true) }
    static func suggest(text: String) async throws -> (choices: [String], provider: String) {
        guard enabled else { throw ChatGPTIdentity.Failure("Writing suggestions are off in AI settings.") }
        let dictionary = EditorDictionary.current
        let protectedTerms = dictionary.terms(in: text).sorted()
        let request = try JSONSerialization.data(withJSONObject: ["selected": text, "protectedTerms": Array(Set(protectedTerms)).sorted()], options: [.sortedKeys])
        let input = String(decoding: request, as: UTF8.self)
        if provider == "ChatGPT", AIUsage.shared.reason == nil {
            do { return (try await choices(text: text, input: input).filter { dictionary.terms(in: $0).sorted() == protectedTerms }, "ChatGPT") }
            catch is CancellationError { throw CancellationError() }
            catch { guard AIConfiguration.fallbackEnabled, AppleIntelligence.status().ready else { throw error } }
        }
        if provider == "ChatGPT", !AIConfiguration.fallbackEnabled { throw ChatGPTIdentity.Failure(AIUsage.shared.reason ?? "ChatGPT is unavailable.") }
        try Task.checkCancellation()
        let suggestions = try await EditorProofreading.proofread(input)
        return (suggestions.filter { dictionary.terms(in: $0).sorted() == protectedTerms },
                provider == "ChatGPT" ? "Apple Intelligence · fallback" : "Apple Intelligence")
    }
    private static var cache: [(key: String, date: Date, choices: [String])] = []
    private static func choices(text: String, input: String) async throws -> [String] {
        let key = ChatGPTConnection.shared.model + "|" + input
        if let saved = cache.first(where: { $0.key == key && Date().timeIntervalSince($0.date) < 600 }) { return saved.choices }
        let response = try await ChatGPTConnection.shared.respond(input, instructions: AssistantPrompts.grammar)
        let values = response.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        var seen = Set<String>([text])
        let choices = Array(values.filter { !$0.isEmpty && $0.utf16.count <= 4000 && !$0.contains("\\") && !$0.contains("$") && seen.insert($0).inserted }.prefix(3))
        cache.removeAll { Date().timeIntervalSince($0.date) >= 600 }; cache.append((key, Date(), choices)); cache = Array(cache.suffix(64))
        return choices
    }
}

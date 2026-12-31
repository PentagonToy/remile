import Foundation

@MainActor final class ChatGPTConnection {
    static let shared = ChatGPTConnection()
    var connected = true
    var credentialUnavailable = false
    var needsSignIn = false
}
enum ChatGPTIdentity {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
}

Task { @MainActor in
    let name = "local.remile.tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    var now = Date()
    let day = ISO8601DateFormatter().string(from: Calendar.current.startOfDay(for: now))
    defaults.set(["day": day, "requests": 1, "input": 20, "output": 6], forKey: "chatgpt.localUsage")
    defaults.set(3, forKey: "chatgpt.dailyLimit")
    let usage = AIUsage(defaults: defaults, monitoring: false, now: { now })
    precondition(usage.limit == 3 && usage.requests == 1)
    precondition(usage.today.chatGPTUnattributed.tokens == AIUsage.Tokens(input: 20, output: 6))
    precondition(usage.showsGPTMark)
    ChatGPTConnection.shared.credentialUnavailable = true
    precondition(usage.needsConnection && usage.showsGPTMark, "Locked GPT keeps its own provider mark")
    ChatGPTConnection.shared.credentialUnavailable = false
    usage.online = false
    precondition(usage.reason == "Offline")
    precondition(!usage.showsGPTMark, "Offline fallback uses the local mark")

    usage.online = true
    precondition(usage.reason == nil && usage.requests == 1)

    try usage.begin()
    usage.identifyChatGPTRequest(model: "terra", name: "GPT-6.1 Terra")
    precondition(usage.active && usage.requests == 2)
    do { try usage.begin(); fatalError("concurrent request") } catch { }
    usage.finish(tokens: AIUsage.Tokens(input: 10, output: 4))
    precondition(!usage.active && usage.today.chatGPTModels["terra"]?.counts.tokens == AIUsage.Tokens(input: 10, output: 4))
    usage.connectionInterrupted()
    precondition(usage.reason == "Reconnecting to ChatGPT")
    usage.retryConnection()
    precondition(usage.reason == nil && usage.requests == 2, "Recovery does not make an inference request")

    try usage.begin()
    usage.identifyChatGPTRequest(model: "luna", name: "GPT-6 Luna")
    usage.finish()
    precondition(usage.reason == "Daily app limit reached")
    usage.pause()
    precondition(usage.reason == "ChatGPT limit reached")
    usage.resume()
    precondition(!usage.paused)

    // Older builds stored counters for an extra provider alongside ChatGPT.
    let usageKey = "assistant.dailyUsage"
    var saved = try JSONSerialization.jsonObject(with: defaults.data(forKey: usageKey)!) as! [String: Any]
    saved["workersAI"] = ["requests": 2, "tokens": ["input": 50, "output": 18]]
    defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: usageKey)
    let restored = AIUsage(defaults: defaults, monitoring: false, now: { now })
    precondition(restored.today.chatGPTModels["luna"]?.counts.requests == 1)
    precondition(restored.today.chatGPTModels["luna"]?.counts.tokens == nil)
    precondition(restored.today.chatGPTUnattributed.requests == 1)
    precondition(restored.today.chatGPT.tokens == AIUsage.Tokens(input: 30, output: 10))
    precondition(restored.requests == 3 && restored.reason == "Daily app limit reached")

    defaults.set(2, forKey: AIUsage.copilotLimitKey)
    let started = try restored.beginCopilot(.repair)
    _ = try restored.beginCopilot(.evidence)
    restored.recordCopilot(AIUsage.Tokens(input: 6, output: 3)!, task: .repair, started: started)
    restored.recordCopilot(AIUsage.Tokens(input: 2, output: 4)!, task: .repair, started: started)
    do {
        try restored.beginCopilot(.repair)
        preconditionFailure("Copilot limit ignored")
    } catch is AIUsage.CopilotLimit {}
    let savedUsage = AIUsage(defaults: defaults, monitoring: false, now: { now })
    precondition(savedUsage.today.copilot.requests == 2 && savedUsage.requests == 3)
    precondition(savedUsage.today.copilotTasks?["repair"]?.requests == 1)
    precondition(savedUsage.today.copilot.tokens == AIUsage.Tokens(input: 8, output: 7))
    precondition(savedUsage.today.copilotTasks?["evidence"]?.tokens == nil)
    defaults.set(5, forKey: "chatgpt.dailyLimit")
    try restored.begin()
    restored.identifyChatGPTRequest(model: "terra", name: "GPT-6.1 Terra")
    now = Calendar.current.date(byAdding: .day, value: 1, to: now)!
    restored.finish(tokens: AIUsage.Tokens(input: 170, output: 92))
    restored.recordCopilot(AIUsage.Tokens(input: 6, output: 3)!, task: .repair, started: started)
    precondition(!restored.copilotLimitReached && restored.today.copilot.requests == 0 && restored.today.copilot.tokens == nil)
    precondition(restored.requests == 0 && restored.today.chatGPT.tokens == nil)
    precondition(restored.reason == nil)

    ChatGPTConnection.shared.connected = false
    precondition(usage.reason == "Connect ChatGPT")
    defaults.removeObject(forKey: "chatgpt.limit100Default")
    defaults.set(50, forKey: "chatgpt.dailyLimit")
    let migrated = AIUsage(defaults: defaults, monitoring: false)
    precondition(migrated.limit == 100)
    defaults.set(25, forKey: "chatgpt.dailyLimit")
    let custom = AIUsage(defaults: defaults, monitoring: false)
    precondition(custom.limit == 25)
    defaults.removePersistentDomain(forName: name)
    print("Passed AI usage policy, model totals, migration and rollover checks")
    exit(0)
}
RunLoop.main.run()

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
    let workersStarted = usage.beginWorkersAI()
    precondition(usage.reason == nil && usage.requests == 1)
    precondition(usage.today.workersAI.requests == 1 && usage.today.workersAI.tokens == nil)
    usage.finishWorkersAI(started: workersStarted, tokens: AIUsage.Tokens(input: 50, output: 18)!)
    _ = usage.beginWorkersAI()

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

    let restored = AIUsage(defaults: defaults, monitoring: false, now: { now })
    precondition(restored.today.chatGPTModels["luna"]?.counts.requests == 1)
    precondition(restored.today.chatGPTModels["luna"]?.counts.tokens == nil)
    precondition(restored.today.chatGPTUnattributed.requests == 1)
    precondition(restored.today.chatGPT.tokens == AIUsage.Tokens(input: 30, output: 10))
    precondition(restored.today.total.requests == 5 && restored.today.total.tokens == AIUsage.Tokens(input: 80, output: 28))

    defaults.set(5, forKey: "chatgpt.dailyLimit")
    try restored.begin()
    restored.identifyChatGPTRequest(model: "terra", name: "GPT-6.1 Terra")
    now = Calendar.current.date(byAdding: .day, value: 1, to: now)!
    restored.finish(tokens: AIUsage.Tokens(input: 170, output: 92))
    restored.finishWorkersAI(started: workersStarted, tokens: AIUsage.Tokens(input: 170, output: 92)!)
    precondition(restored.today.total.requests == 0 && restored.today.total.tokens == nil)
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
    print("Passed AI usage policy, provider totals, migration and rollover checks")
    exit(0)
}
RunLoop.main.run()

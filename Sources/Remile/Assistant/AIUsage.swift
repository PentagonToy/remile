import SwiftUI
import Network

/// Bounded local counters; never a claim about the account's remaining allowance.
@MainActor final class AIUsage: ObservableObject {
    static let shared = AIUsage()
    @Published var online = true
    @Published private(set) var active = false
    @Published private(set) var today: Day
    @Published private(set) var paused = false
    @Published private(set) var reconnecting = false
    private var recoveryTask: Task<Void, Never>?
    private let monitor = NWPathMonitor()
    private let defaults: UserDefaults
    private let now: () -> Date
    private var chatGPTModel: String?
    private var chatGPTStarted: Date?

    struct Tokens: Codable, Equatable {
        let input: Int
        let output: Int

        init?(input: Int?, output: Int?) {
            guard let input, let output, input >= 0, output >= 0 else { return nil }
            self.input = input
            self.output = output
        }
    }

    struct Counts: Codable {
        var requests = 0
        private(set) var tokens: Tokens?

        mutating func add(_ tokens: Tokens?) {
            guard let tokens else { return }
            let (input, inputOverflow) = (self.tokens?.input ?? 0).addingReportingOverflow(tokens.input)
            let (output, outputOverflow) = (self.tokens?.output ?? 0).addingReportingOverflow(tokens.output)
            self.tokens = Tokens(input: inputOverflow ? Int.max : input, output: outputOverflow ? Int.max : output)
        }

        static func sum(_ counts: [Self]) -> Self {
            counts.reduce(into: Self()) { total, count in
                total.requests += count.requests
                total.add(count.tokens)
            }
        }
    }

    struct Model: Codable {
        let name: String
        var counts = Counts()
    }

    enum CopilotTask: String { case evidence, repair }

    struct Day: Codable {
        // Optional so stored days from earlier versions keep their ChatGPT counts.
        var copilotTasks: [String: Counts]?
        var copilot: Counts { Counts.sum(Array((copilotTasks ?? [:]).values)) }

        let date: Date
        var chatGPTUnattributed = Counts()
        var chatGPTModels: [String: Model] = [:]

        var chatGPT: Counts { Counts.sum([chatGPTUnattributed] + chatGPTModels.values.map(\.counts)) }
    }

    private static let usageKey = "assistant.dailyUsage"
    var requests: Int { today.chatGPT.requests }
    var limit: Int { max(1, defaults.object(forKey: "chatgpt.dailyLimit") as? Int ?? 100) }
    var needsConnection: Bool {
        let connection = ChatGPTConnection.shared
        return !connection.connected || connection.credentialUnavailable || connection.needsSignIn
    }
    var showsGPTMark: Bool { needsConnection || reason == nil }
    var reason: String? {
        if NetworkAccess.offline { return "Offline mode" }
        if !online { return "Offline" }
        if !ChatGPTConnection.shared.connected { return "Connect ChatGPT" }
        if ChatGPTConnection.shared.needsSignIn { return "Sign in to ChatGPT again" }
        if ChatGPTConnection.shared.credentialUnavailable { return "Unlock connection in Settings" }
        if paused { return "ChatGPT limit reached" }
        if Calendar.current.isDate(today.date, inSameDayAs: now()) && requests >= limit { return "Daily app limit reached" }
        if reconnecting { return "Reconnecting to ChatGPT" }
        return nil
    }
    init(defaults: UserDefaults = .standard, monitoring: Bool = true, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        today = Self.loadDay(defaults: defaults, date: Calendar.current.startOfDay(for: now()))
        paused = defaults.bool(forKey: "chatgpt.usagePaused")
        if !defaults.bool(forKey: "chatgpt.limit100Default") {
            if defaults.object(forKey: "chatgpt.dailyLimit") == nil || defaults.integer(forKey: "chatgpt.dailyLimit") == 50 { defaults.set(100, forKey: "chatgpt.dailyLimit") }
            defaults.set(true, forKey: "chatgpt.limit100Default")
        }
        monitor.pathUpdateHandler = { [weak self] path in Task { @MainActor in
            guard let self else { return }; let wasOffline = !self.online; self.online = path.status == .satisfied
            if wasOffline && self.online { self.retryConnection() }
        } }
        if monitoring { monitor.start(queue: DispatchQueue(label: "local.remile.assistant-network")) }
    }
    struct CopilotLimit: LocalizedError {
        var errorDescription: String? { "Daily Copilot request limit reached in remile." }
    }
    static let copilotLimitKey = "copilot.dailyLimit"
    var copilotLimitReached: Bool {
        let limit = max(1, defaults.object(forKey: Self.copilotLimitKey) as? Int ?? 100)
        return Calendar.current.isDate(today.date, inSameDayAs: now()) && today.copilot.requests >= limit
    }

    @discardableResult
    func beginCopilot(_ task: CopilotTask) throws -> Date {
        refreshDay()
        guard !copilotLimitReached else { throw CopilotLimit() }
        if today.copilotTasks == nil { today.copilotTasks = [:] }
        today.copilotTasks?[task.rawValue, default: Counts()].requests += 1
        persist()
        return today.date
    }

    func recordCopilot(_ tokens: Tokens, task: CopilotTask, started: Date) {
        refreshDay()
        guard started == today.date else { return }
        today.copilotTasks?[task.rawValue]?.add(tokens)
        persist()
    }

    func begin() throws {
        refreshDay()
        if let reason { throw ChatGPTIdentity.Failure(reason) }
        guard !active else { throw ChatGPTIdentity.Failure("ChatGPT is answering another request.") }
        active = true
        chatGPTStarted = today.date
        today.chatGPTUnattributed.requests += 1
        persist()
    }

    func identifyChatGPTRequest(model id: String, name: String) {
        refreshDay()
        guard chatGPTStarted == today.date, chatGPTModel == nil else { return }
        chatGPTModel = id
        today.chatGPTUnattributed.requests -= 1
        today.chatGPTModels[id, default: Model(name: name)].counts.requests += 1
        persist()
    }

    func finish(tokens: Tokens? = nil) {
        refreshDay()
        if chatGPTStarted == today.date, let tokens {
            if let chatGPTModel {
                today.chatGPTModels[chatGPTModel]?.counts.add(tokens)
            } else {
                today.chatGPTUnattributed.add(tokens)
            }
            persist()
        }
        chatGPTStarted = nil
        chatGPTModel = nil
        active = false
    }

    func pause() { paused = true; defaults.set(true, forKey: "chatgpt.usagePaused") }
    func resume() { paused = false; defaults.set(false, forKey: "chatgpt.usagePaused") }
    func connectionInterrupted() {
        reconnecting = true; recoveryTask?.cancel()
        recoveryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.reconnecting = false
        }
    }
    func retryConnection() { recoveryTask?.cancel(); recoveryTask = nil; reconnecting = false }
    func refreshDay() {
        let date = Calendar.current.startOfDay(for: now())
        guard date != today.date else { return }
        today = Self.loadDay(defaults: defaults, date: date)
    }

    private static func loadDay(defaults: UserDefaults, date: Date) -> Day {
        if let data = defaults.data(forKey: usageKey), let saved = try? JSONDecoder().decode(Day.self, from: data) {
            return saved.date == date ? saved : Day(date: date)
        }
        var day = Day(date: date)
        let legacy = defaults.dictionary(forKey: "chatgpt.localUsage")
        if legacy?["day"] as? String == ISO8601DateFormatter().string(from: date) {
            day.chatGPTUnattributed.requests = max(0, legacy?["requests"] as? Int ?? 0)
            let input = legacy?["input"] as? Int ?? 0
            let output = legacy?["output"] as? Int ?? 0
            if input > 0 || output > 0 {
                day.chatGPTUnattributed.add(Tokens(input: input, output: output))
            }
        }
        return day
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(today) { defaults.set(data, forKey: Self.usageKey) }
    }
}

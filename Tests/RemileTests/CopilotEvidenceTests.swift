import XCTest
@testable import Remile

final class CopilotEvidenceTests: XCTestCase {
    @MainActor func testEvidenceSessionDisablesToolsAndDiscovery() {
        let options = CopilotEvidence.configuration("Verify passages.")
        XCTAssertEqual(options["enableConfigDiscovery"] as? Bool, false)
        XCTAssertEqual((options["tools"] as? [String: [String]])?["availableTools"], [])
        XCTAssertEqual((options["systemMessage"] as? [String: String])?["mode"], "replace")
        XCTAssertEqual((options["permissions"] as? [String: Any])?["mode"] as? String, "manual")
    }

    @MainActor func testDisablingExtensionClearsEvidenceChoiceAndConnectionState() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: CopilotExtension.activationPreference)
        defaults.set(true, forKey: CopilotExtension.evidencePreference)
        defaults.set(true, forKey: CopilotExtension.preference)
        let copilot = CopilotExtension(defaults: defaults)
        copilot.setActivated(false)
        XCTAssertFalse(defaults.bool(forKey: CopilotExtension.evidencePreference))
        XCTAssertFalse(CopilotExtension.isEnabled(in: defaults))
        XCTAssertFalse(CopilotFeatures.usesEvidence(in: defaults))
    }

    @MainActor func testFeatureChoicesGateWordCompletionAndEvidenceIndependently() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let copilot = CopilotExtension(defaults: defaults)
        copilot.apply([])
        XCTAssertFalse(defaults.bool(forKey: CopilotExtension.activationPreference))
        copilot.apply(.evidence)
        defaults.set(true, forKey: CopilotExtension.evidencePreference)
        XCTAssertTrue(CopilotFeatures.usesEvidence(in: defaults))
        copilot.selectCompletion(copilot: true)
        XCTAssertFalse(CopilotExtension.isEnabled(in: defaults))
        copilot.apply(.both)
        XCTAssertTrue(CopilotFeatures.usesEvidence(in: defaults))
        XCTAssertTrue(CopilotExtension.isEnabled(in: defaults))
        defaults.set(TeXRepairProvider.copilot.rawValue, forKey: TeXRepairProvider.preference)
        copilot.apply(.completion)
        XCTAssertEqual(defaults.string(forKey: TeXRepairProvider.preference), "Manual")
        defaults.set("ChatGPT", forKey: TeXRepairProvider.preference)
        copilot.setActivated(false)
        XCTAssertEqual(defaults.string(forKey: TeXRepairProvider.preference), "ChatGPT")
        copilot.apply(.completion)
        XCTAssertFalse(CopilotFeatures.usesEvidence(in: defaults))
        XCTAssertFalse(defaults.bool(forKey: CopilotExtension.evidencePreference))
        XCTAssertTrue(CopilotExtension.isEnabled(in: defaults))
    }

    @MainActor func testDeviceLoginUsesOnlyTheApprovedAccount() async throws {
        var calls: [String] = []
        var shown: [String] = []
        let id = try await CopilotEvidence.authenticate(showCode: { shown.append($0) }) { method, params in
            calls.append(method)
            if calls.count == 1 {
                XCTAssertEqual(params, ["kind": "gitHub", "method": "device-code"])
                return ["flowId": "flow"]
            }
            XCTAssertEqual(params, ["flowId": "flow"])
            if calls.count == 2 {
                return ["kind": "device-code", "verificationUri": "https://github.com/login/device", "userCode": "TEST"]
            }
            return ["kind": "completed", "account": ["kind": "gitHub", "accountId": "selected", "supportsInference": true] as [String: Any]]
        }
        XCTAssertEqual(calls, ["account.authenticate.begin", "account.authenticate.advance", "account.authenticate.advance"])
        XCTAssertEqual(shown, ["TEST"])
        XCTAssertEqual(id, "selected")
    }

    @MainActor func testDeviceLoginRejectsRedirectsAndPlaintextStorage() async {
        for url in ["https://example.org", "https://github.com/login/device"] {
            var shown = false
            var count = 0
            do {
                _ = try await CopilotEvidence.authenticate(showCode: { _ in shown = true }) { _, _ in
                    count += 1
                    if count == 1 { return ["flowId": "flow"] }
                    if count == 2 { return ["kind": "device-code", "verificationUri": url, "userCode": "TEST"] }
                    return ["kind": "plaintext-consent-required"]
                }
                XCTFail("Unexpected authentication success")
            } catch {
                XCTAssertEqual(shown, url == "https://github.com/login/device")
                XCTAssertEqual(count, shown ? 3 : 2)
            }
        }
    }

    @MainActor func testRepairCacheSeparatesAccountsAndProviders() async throws {
        let scope = UUID().uuidString
        var requests = 0
        func suggest(_ account: String?, _ log: String = "error") async throws {
            let result = try await TeXFixCache.resolve(scope: account, file: "a.tex", source: "typo", payload: log) {
                requests += 1
                return #"{"before":"typo","after":"fixed","reason":"Correct a typo."}"#
            }
            XCTAssertEqual(try result.edit?.applying(to: "typo"), "fixed")
        }
        try await suggest(scope)
        try await suggest(scope)
        XCTAssertEqual(requests, 1)
        try await suggest(scope, "different")
        try await suggest("copilot/" + scope)
        try await suggest("copilot/other/" + scope)
        try await suggest(nil)
        try await suggest(nil)
        XCTAssertEqual(requests, 6)
    }

    @MainActor func testLiveCopilotRepair() async throws {
        guard ProcessInfo.processInfo.environment["REMILE_LIVE_COPILOT_REPAIR"] == "1" else {
            throw XCTSkip("Opt in to send one synthetic LaTeX error to the connected SDK.")
        }
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var fixture = original
        fixture[NetworkAccessGate.preference] = false
        defaults.setVolatileDomain(fixture, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        let client = try CopilotEvidence()
        defer { client.stop() }
        let scope = try await client.accountScope()
        let source = "\\documentclass{article}\n\\begin{document}\n\\textbff{Hello}\n\\end{document}"
        let error = TeXDiagnostic(id: 1, severity: .error, message: "Undefined control sequence: \\textbff", file: "a.tex", line: 3)
        let input = TeXDiagnostics.repairEvidence(selected: error, focus: error, entries: [error], file: "a.tex",
                                                  excerpt: source, main: "a.tex", preamble: source)
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: input), as: UTF8.self)
        let usage = AIUsage.shared
        usage.refreshDay()
        let before = usage.today.copilot.requests
        let result = try await TeXFixCache.resolve(scope: scope, file: "a.tex", source: source, payload: payload) {
            try await client.respond(payload, instructions: AssistantPrompts.latexRepair, task: .repair)
        }
        XCTAssertEqual(try result.edit?.applying(to: source), source.replacingOccurrences(of: "textbff", with: "textbf"))
        XCTAssertEqual(usage.today.copilot.requests, before + 1)
        print("Copilot reported token counts:", usage.today.copilotTasks?["repair"]?.tokens != nil)
    }

    @MainActor func testLiveSDKWithSyntheticEvidence() async throws {
        guard let path = ProcessInfo.processInfo.environment["REMILE_LIVE_COPILOT_EVIDENCE"] else {
            throw XCTSkip("Set REMILE_LIVE_COPILOT_EVIDENCE to a disposable SDK directory for a live check.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try await CopilotRuntime.installSDK(in: directory)
        XCTAssertTrue(CopilotRuntime.sdkInstalled(in: directory))
        let client = try CopilotEvidence(directory: directory)
        defer { client.stop() }
        let scope = try await client.accountScope()
        let root = directory.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let passage = "In turbulent flames, large eddy simulation resolves large turbulent motions and models smaller scales."
        try passage.write(to: folder.appendingPathComponent("Example.md"), atomically: true, encoding: .utf8)
        let index = LibraryIndex(location: root.appendingPathComponent("index.sqlite"))
        try await index.add(folder)
        try await index.refresh { _ in }
        let engine = AssistantEngine(status: { (true, "GitHub Copilot") }) { input, instructions, _ in
            try await client.respond(input, instructions: instructions)
        }
        let result = try await SearchEvidence.find("Large eddy simulation resolves large turbulent motions in turbulent flames.",
                                                   index: index, filter: .init(), engine: engine, cacheScope: scope)
        XCTAssertEqual(result.hits.first?.evidence, .direct)
        XCTAssertTrue(passage.contains(try XCTUnwrap(result.hits.first?.excerpt)))
    }
}

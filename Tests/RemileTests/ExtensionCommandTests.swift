import XCTest
@testable import Remile

final class ExtensionCommandTests: XCTestCase {
    @MainActor func testCopilotSetupOpensAISettingsInTheCurrentWorkspace() async {
        let home = HomeModel()
        home.showWorkspace(.search)

        var request = EditorBridge.Request(operation: "extensions", file: "copilot")
        request.action = "open"
        request.show = true
        let response = await ExtensionCommands.handle(request, home: home)

        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual(response["extension"] as? String, "copilot")
        XCTAssertEqual(home.page, .search)
        XCTAssertEqual(home.settingsPage, .assistant)
        XCTAssertTrue(home.settingsPresented)
        home.settingsPresented = false
        XCTAssertNil(home.settingsPage)
    }

    @MainActor func testCopilotActivationReportsEvidenceOnlyAndCanResumeSavedSetup() throws {
        let suite = "remile.cli.extensions." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let item = ExtensionCommands.Extension.copilot
        XCTAssertEqual(item.setStates(in: defaults), ["off"])

        defaults.set(CopilotFeatures.evidence.rawValue, forKey: CopilotFeatures.key)
        defaults.set("test-account", forKey: CopilotEvidence.accountKey)
        defaults.set(true, forKey: CopilotExtension.activationPreference)
        defaults.set(true, forKey: CopilotExtension.evidencePreference)
        let detail = item.detail(in: defaults)
        XCTAssertEqual(detail["enabled"] as? Bool, true)
        XCTAssertEqual(detail["features"] as? [String: Bool], ["completion": false, "evidence": true, "latexRepair": false])
        defaults.set(TeXRepairProvider.copilot.rawValue, forKey: TeXRepairProvider.preference)
        defaults.set(false, forKey: CopilotExtension.evidencePreference)
        XCTAssertEqual(item.detail(in: defaults)["features"] as? [String: Bool],
                       ["completion": false, "evidence": false, "latexRepair": true])
        defaults.set(true, forKey: CopilotExtension.evidencePreference)

        let copilot = CopilotExtension(defaults: defaults)
        copilot.setActivated(false)
        XCTAssertFalse(item.isEnabled(in: defaults))
        XCTAssertEqual(item.setStates(in: defaults), ["off", "on"])
        copilot.setActivated(true)
        XCTAssertTrue(item.isEnabled(in: defaults))
        XCTAssertFalse(CopilotFeatures.usesEvidence(in: defaults))

        copilot.setActivated(false)
        defaults.removeObject(forKey: CopilotEvidence.accountKey)
        XCTAssertEqual(item.setStates(in: defaults), ["off"])
    }

    @MainActor func testLiveSyncDetailsExplainTheExplicitAcknowledgement() throws {
        let suite = "remile.cli.extensions." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let detail = ExtensionCommands.Extension.overleafLiveSync.detail(in: defaults)
        XCTAssertEqual(detail["setStates"] as? [String], ["off"])
        XCTAssertEqual(detail["notice"] as? String, OverleafLiveSyncPreference.notice)
        XCTAssertEqual((detail["commands"] as? [String])?.last,
                       "remile extensions set --id overleaf-live-sync --state on --acknowledge-live-sync")
    }

    @MainActor func testObsidianCannotBeToggledAsAnExtension() async {
        for state in ["on", "off"] {
            var request = EditorBridge.Request(operation: "extensions", file: "obsidian")
            request.action = "set"
            request.kind = state
            let response = await ExtensionCommands.handle(request)
            XCTAssertEqual(response["ok"] as? Bool, false)
            XCTAssertEqual(response["code"] as? String, "unsupported_action")
        }
    }
}

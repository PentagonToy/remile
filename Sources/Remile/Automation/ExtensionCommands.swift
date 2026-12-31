import Foundation

@MainActor
enum ExtensionCommands {
    enum Extension: String, CaseIterable {
        case zotero, copilot, obsidian, remarkable, overleafLiveSync = "overleaf-live-sync"

        var title: String {
            switch self {
            case .zotero: "Zotero"
            case .copilot: "GitHub Copilot"
            case .obsidian: "Obsidian"
            case .remarkable: "reMarkable"
            case .overleafLiveSync: "Overleaf live sync"
            }
        }

        @MainActor func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
            switch self {
            case .zotero: defaults.bool(forKey: ZoteroAccess.enabledKey)
            case .copilot: defaults.bool(forKey: CopilotExtension.activationPreference)
            case .obsidian: ShelterStorage.linkedVault(defaults: defaults) != nil
            case .remarkable: (try? RemarkableExtensionAccess.requireEnabled(in: defaults)) != nil
            case .overleafLiveSync: defaults.bool(forKey: OverleafLiveSyncPreference.key)
            }
        }

        var openCommand: String { "remile extensions open --id \(rawValue) --show" }
        func setCommand(_ state: String) -> String { "remile extensions set --id \(rawValue) --state \(state)" }

        @MainActor func setStates(in defaults: UserDefaults = .standard) -> [String] {
            switch self {
            case .obsidian: return []
            case .zotero: return ["off", "on"]
            case .copilot:
                return isEnabled(in: defaults) || CopilotExtension.canReactivate(in: defaults) ? ["off", "on"] : ["off"]
            case .remarkable:
                return defaults.integer(forKey: RemarkableExtensionAccess.consentKey) == RemarkableExtensionAccess.consentVersion
                    ? ["off", "on"] : ["off"]
            case .overleafLiveSync: return isEnabled(in: defaults) ? ["off", "on"] : ["off"]
            }
        }

        @MainActor func summary(in defaults: UserDefaults = .standard) -> [String: Any] {
            ["id": rawValue, "name": title, "enabled": isEnabled(in: defaults), "setStates": setStates(in: defaults),
             "connectWithCLI": self == .obsidian, "openCommand": openCommand]
        }

        @MainActor func detail(in defaults: UserDefaults = .standard) -> [String: Any] {
            var result = summary(in: defaults)
            result["commands"] = commands(in: defaults)
            if self == .overleafLiveSync { result["notice"] = OverleafLiveSyncPreference.notice }
            if self == .copilot {
                result["features"] = ["completion": CopilotExtension.isEnabled(in: defaults),
                                      "evidence": CopilotFeatures.usesEvidence(in: defaults),
                                      "latexRepair": CopilotFeatures.usesRepair(in: defaults)]
            }
            return result
        }

        @MainActor func commands(in defaults: UserDefaults = .standard) -> [String] {
            switch self {
            case .obsidian: return ["remile extensions connect --id obsidian --vault /absolute/vault",
                                    "remile extensions disconnect --id obsidian"]
            case .overleafLiveSync: return [setCommand("off"), setCommand("on") + " --acknowledge-live-sync"]
            default: return setStates(in: defaults).map(setCommand) + [openCommand]
            }
        }

        @MainActor var statusLine: String {
            "\(title) (\(rawValue)) — \(isEnabled() ? "Enabled" : "Disabled")"
        }
    }

    static func handle(_ request: EditorBridge.Request, home: HomeModel? = nil) async -> [String: Any] {
        do {
            switch request.action {
            case "list":
                if request.kind == "text" {
                    let lines = Extension.allCases.map(\.statusLine)
                    return ["ok": true, "text": (lines + ["", "Run remile extensions show --id ID --format text for available commands."]).joined(separator: "\n")]
                }
                return ["ok": true, "extensions": Extension.allCases.map { $0.summary() }]
            case "open":
                guard request.show == true else { throw Failure("Add --show to open setup.") }
                guard let home else { throw Failure("Open remile to show setup.") }
                let focus = request.file.flatMap(Extension.init(rawValue:))
                if request.file != nil, focus == nil { throw Failure("Choose an extension ID from extensions list.") }
                if focus == .copilot {
                    home.settingsPage = .assistant
                    return ["ok": true, "extension": Extension.copilot.rawValue]
                }
                home.showWorkspace(.extensions)
                guard home.page == .extensions else { throw Failure("Finish the current editor action and try again.") }
                home.focusedExtension = focus
                return ["ok": true, "extension": focus?.rawValue as Any? ?? NSNull()]
            default: break
            }
            guard let item = request.file.flatMap(Extension.init(rawValue:)) else {
                throw Failure("Choose an extension ID from extensions list.")
            }
            switch request.action {
            case "show":
                let detail = item.detail()
                if request.kind == "text" {
                    var lines = [item.statusLine]
                    if let features = detail["features"] as? [String: Bool] {
                        lines.append("Word completion — \(features["completion"] == true ? "On" : "Off")")
                        lines.append("Find evidence — \(features["evidence"] == true ? "On" : "Off")")
                    }
                    if let notice = detail["notice"] as? String { lines.append(notice) }
                    lines += [""] + item.commands()
                    return ["ok": true, "text": lines.joined(separator: "\n")]
                }
                return ["ok": true, "extension": detail]
            case "set":
                guard request.kind == "on" || request.kind == "off" else { throw Failure("Use --state on or off.") }
                try await set(item, enabled: request.kind == "on", acknowledgeLiveSync: request.acknowledgeLiveSync == true)
            case "connect", "disconnect":
                if item == .copilot {
                    throw Failure("Manage GitHub Copilot in Settings → AI.", next: item.openCommand)
                }
                guard item == .obsidian else { throw Failure("Use the Extensions workspace to connect this provider.") }
                let vaults = RemileWindows.shared.models.map(\.shelter)
                try prepareStorage(vaults)
                if request.action == "connect" {
                    guard let path = request.source, path.hasPrefix("/") else { throw Failure("Use an absolute Obsidian vault path.") }
                    let url = URL(fileURLWithPath: path, isDirectory: true)
                    let vault = try await Task.detached(priority: .userInitiated) { try ShelterStorage.prepareLink(to: url) }.value
                    try prepareStorage(vaults)
                    UserDefaults.standard.set(vault.path, forKey: ShelterStorage.vaultPreference)
                } else {
                    UserDefaults.standard.removeObject(forKey: ShelterStorage.vaultPreference)
                }
                NotificationCenter.default.post(name: StoragePaths.changed, object: nil)
            default:
                throw Failure("Use extensions --help to choose an action.")
            }
            return ["ok": true, "extension": item.summary()]
        } catch let failure as Failure {
            var result: [String: Any] = ["ok": false, "error": failure.localizedDescription]
            result["code"] = failure.code
            result["next"] = failure.next
            return result
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    private static func set(_ item: Extension, enabled: Bool, acknowledgeLiveSync: Bool) async throws {
        if item == .obsidian {
            throw Failure("Use extensions connect or disconnect for Obsidian.", code: "unsupported_action",
                          next: "remile extensions show --id obsidian")
        }
        if item == .copilot, CopilotExtension.shared.busy {
            throw Failure("Wait for the GitHub Copilot connection to finish.", code: "extension_busy")
        }
        if item.isEnabled() == enabled { return }
        let defaults = UserDefaults.standard
        if item == .overleafLiveSync, enabled, !acknowledgeLiveSync {
            throw Failure(OverleafLiveSyncPreference.notice + " Add --acknowledge-live-sync if you accept this risk.",
                          code: "acknowledgement_required", next: "remile extensions show --id overleaf-live-sync")
        }
        if enabled, item != .overleafLiveSync, !item.setStates().contains("on") {
            throw Failure("Complete setup for \(item.title) in the app. Run \(item.openCommand).",
                          code: "extension_setup_required", next: item.openCommand)
        }
        switch item {
        case .zotero:
            defaults.set(enabled, forKey: ZoteroAccess.enabledKey)
            if !enabled { await ZoteroCitationSources.shared.clear() }
        case .copilot:
            CopilotExtension.shared.setActivated(enabled)
        case .remarkable:
            defaults.set(enabled, forKey: RemarkableExtensionAccess.enabledKey)
        case .overleafLiveSync:
            defaults.set(enabled, forKey: OverleafLiveSyncPreference.key)
        case .obsidian:
            break
        }
    }

    private static func prepareStorage(_ vaults: [ShelterVault]) throws {
        for vault in vaults { vault.reader.flushTextAutosave() }
        guard !vaults.contains(where: { $0.isOperating || $0.reader.dirty || $0.reader.isComposingText?() == true }) else {
            throw Failure("Finish your current Shelter edits before changing vaults.")
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        let code: String?
        let next: String?
        init(_ message: String, code: String? = nil, next: String? = nil) {
            errorDescription = message
            self.code = code
            self.next = next
        }
    }
}

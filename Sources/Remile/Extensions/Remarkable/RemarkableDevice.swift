import Foundation
import Security

enum RemarkableExtensionAccess {
    static let enabledKey = "extensions.remarkable.enabled"
    static let consentKey = "extensions.remarkable.consent"
    static let consentVersion = 2
    static func requireEnabled(in defaults: UserDefaults = .standard) throws {
        guard defaults.bool(forKey: enabledKey), defaults.integer(forKey: consentKey) == consentVersion else { throw ReferenceFailure("Enable reMarkable in Extensions.") }
    }
}

struct RemarkableCloudItem: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let revision: String
    var parentID: String? = nil
    var folder: Bool? = nil
    var isFolder: Bool { folder == true }
    static func selectionBatches(_ ids: Set<String>) -> [[String]] {
        let ordered = ids.sorted()
        return stride(from: 0, to: ordered.count, by: 200).map { Array(ordered[$0..<min($0 + 200, ordered.count)]) }
    }
    var createdTime: String? = nil
    var createdDate: Date? {
        guard let raw = createdTime, let value = Double(raw), value.isFinite, value > 0, value < 253402300799000 else { return nil }
        return Date(timeIntervalSince1970: value / 1000)
    }
    var modifiedTime: String? = nil
    var modifiedDate: Date? {
        guard let raw = modifiedTime, let value = Double(raw), value.isFinite, value > 0, value < 253402300799000 else { return nil }
        return Date(timeIntervalSince1970: value / 1000)
    }
    var fileType: String? = nil
    var fields: [String: String]? = nil
}
struct RemarkableFolderScope: Codable, Equatable, Identifiable, Sendable {
    static let unfiledID = ":unfiled"
    var id: String
    var name: String
}

struct RemarkableCloudReply: Decodable, Sendable {
    struct Page: Decodable, Sendable {
        let id: String
        let backgroundPage: Int?
        let svg: String?
        let bounds: [Double]?
    }
    let ok: Bool
    var error: String?
    var warning: String?
    var token: String?
    var documents: [RemarkableCloudItem]?
    var pages: [Page]?
    var background: String?
    var revision: String?
    var modifiedTime: String?
}

struct RemarkableDevices {
    static let legacy = ":legacy"
    private static let addressesKey = "extensions.remarkable.ssh.devices"
    private static let activeKey = "extensions.remarkable.ssh.active"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var addresses: [String] { defaults.stringArray(forKey: Self.addressesKey) ?? [] }
    var selected: String? { defaults.string(forKey: Self.activeKey) }

    func active(hasLegacy: Bool) -> String? {
        if let selected, addresses.contains(selected) || (hasLegacy && selected == Self.legacy) { return selected }
        return addresses.first ?? (hasLegacy ? Self.legacy : nil)
    }

    func save(_ address: String) {
        if !addresses.contains(address) { defaults.set(addresses + [address], forKey: Self.addressesKey) }
        select(address)
    }

    func migrateLegacy() -> Bool {
        guard let token = RemarkableCredentials.read(), let address = Self.legacyAddress(in: token) else {
            return RemarkableCredentials.exists()
        }
        do {
            if !addresses.contains(address) {
                try RemarkableCredentials.save(token, device: address)
                defaults.set(addresses + [address], forKey: Self.addressesKey)
            }
            if selected == Self.legacy { select(address) }
            try RemarkableCredentials.remove(device: Self.legacy)
        } catch {
            return !addresses.contains(address)
        }
        return false
    }

    static func legacyAddress(in token: String) -> String? {
        guard let connection = try? JSONDecoder().decode(LegacyConnection.self, from: Data(token.utf8)),
              connection.transport == "ssh",
              connection.host.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9.-]{0,252}$"#, options: .regularExpression) != nil,
              !connection.host.contains("..")
        else { return nil }
        return connection.host.lowercased()
    }

    private struct LegacyConnection: Decodable {
        let transport: String
        let host: String
    }

    func select(_ address: String?) { defaults.set(address, forKey: Self.activeKey) }

    func remove(_ address: String) {
        defaults.set(addresses.filter { $0 != address }, forKey: Self.addressesKey)
        if selected == address { select(nil) }
    }
}

enum RemarkableCredentials {
    private static func query(device: String = RemarkableDevices.legacy) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.remile.extensions.remarkable",
            kSecAttrAccount as String: device == RemarkableDevices.legacy ? "ssh-device" : "ssh-device:" + device,
            kSecAttrSynchronizable as String: false,
        ]
    }
    static func exists(matching item: [String: Any]? = nil) -> Bool {
        let request = (item ?? query()).merging([
            kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]) { _, new in new }
        return KeychainAccess.read(matching: request, interactive: false).status == errSecSuccess
    }
    static func read(device: String = RemarkableDevices.legacy, interactive: Bool = false) -> String? {
        read(matching: query(device: device), interactive: interactive)
    }
    static func read(matching item: [String: Any], interactive: Bool = false) -> String? {
        let request = item.merging([
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]) { _, new in new }
        return KeychainAccess.data(matching: request, interactive: interactive)
            .flatMap { String(data: $0, encoding: .utf8) }
    }
    static func save(_ token: String, device: String) throws {
        guard !token.isEmpty, token.utf8.count <= 16000,
            KeychainAccess.store(
                Data(token.utf8), matching: query(device: device),
                attributes: [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly])
                == errSecSuccess
        else {
            throw ReferenceFailure(
                "The connection could not be saved in Keychain. Your account has not been connected.")
        }
    }
    static func remove(device: String) throws {
        let result = KeychainAccess.remove(matching: query(device: device))
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw ReferenceFailure("Keychain could not remove the connection. Try again.")
        }
    }
}

/// Retain an approved credential only for this model's lifetime, never in preferences or files.
@MainActor final class RemarkableCredentialSession {
    private var token: String?
    private let reader: (Bool) -> String?
    init(reader: @escaping (Bool) -> String? = { RemarkableCredentials.read(interactive: $0) }) { self.reader = reader }
    func read(interactive: Bool = false) -> String? {
        if let token { return token }
        token = reader(interactive)
        return token
    }
    func remember(_ token: String) { self.token = token }
    func clear() { token = nil }
}

actor RemarkableCloudWorker {
    func call(
        python: String, operation: String, token: String? = nil, code: String? = nil, id: String? = nil,
        directory: URL? = nil, ids: [String]? = nil
    ) async throws -> RemarkableCloudReply {
        try Task.checkCancellation()
        try RemarkableExtensionAccess.requireEnabled()
        try NetworkAccess.requireOnline()
        guard python.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: python) else {
            throw ReferenceFailure("Set up connection tools in Extensions.")
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let paths = [
            Bundle.main.resourceURL?.appendingPathComponent("Extensions/reMarkable/ssh.py"),
            root.appendingPathComponent("others/extensions/remarkable/ssh.py"),
        ].compactMap { $0 }
        guard let script = paths.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw ReferenceFailure("The reMarkable connection helper is missing.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remile-cloud-" + UUID().uuidString)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("reply.json")
        guard FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let input = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-I", "-B", script.path]
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8",
        ]
        process.standardInput = input
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        var request: [String: Any] = ["operation": operation]
        if let token { request["token"] = token }
        if let code { request["code"] = code }
        if let id { request["id"] = id }
        if let directory { request["directory"] = directory.path }
        if let ids { request["ids"] = ids }
        let data = try JSONSerialization.data(withJSONObject: request)
        guard data.count <= 32768 else { throw ReferenceFailure("The connection request exceeds its limit.") }
        try process.run()
        do {
            try input.fileHandleForWriting.write(contentsOf: data)
            try input.fileHandleForWriting.close()
            let deadline = ContinuousClock.now.advanced(
                by: .seconds(["receive", "describe"].contains(operation) ? 180 : 90))
            while process.isRunning {
                try Task.checkCancellation()
                try RemarkableExtensionAccess.requireEnabled()
                try NetworkAccess.requireOnline()
                let bytes = (try output.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
                guard bytes <= 4_000_000, ContinuousClock.now < deadline else {
                    throw ReferenceFailure(
                        "The device request exceeded its time or output limit. Try a smaller document.")
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            if process.isRunning {
                // The SSH helper creates a process group so cancellation also stops transfers.
                kill(-process.processIdentifier, SIGTERM)
                if process.isRunning { process.terminate() }
                for _ in 0..<20 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
                if process.isRunning { kill(-process.processIdentifier, SIGKILL); kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
            }
            throw error
        }
        try Task.checkCancellation()
        let bytes = try Data(contentsOf: output)
        guard bytes.count <= 4_000_000, process.terminationStatus == 0 else {
            throw ReferenceFailure("The connection helper could not complete the request.")
        }
        let reply = try JSONDecoder().decode(RemarkableCloudReply.self, from: bytes)
        guard reply.ok else { throw ReferenceFailure(reply.error ?? "The device request failed.") }
        return reply
    }
}

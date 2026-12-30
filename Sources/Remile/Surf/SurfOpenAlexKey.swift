import Foundation
import Security

enum SurfOpenAlexKey {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.remile.app.openalex",
            kSecAttrAccount as String: "surf",
            kSecAttrSynchronizable as String: false,
        ]
    }

    static func isSaved() -> Bool? {
        var request = query
        request[kSecReturnAttributes as String] = true
        switch KeychainAccess.read(matching: request, interactive: false).status {
        case errSecSuccess: return true
        case errSecItemNotFound: return false
        default: return nil
        }
    }

    static func load() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        let result = KeychainAccess.read(matching: request, interactive: false)
        guard result.status == errSecSuccess, let data = result.data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ input: String) throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count <= 512, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ReferenceFailure("Check the OpenAlex API key and try again.")
        }
        let status = KeychainAccess.store(Data(key.utf8), matching: query,
                                          attributes: [kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly])
        guard status == errSecSuccess else {
            throw ReferenceFailure("Could not save your OpenAlex API key in Keychain. Try again.")
        }
    }

    static func remove() throws {
        let status = KeychainAccess.remove(matching: query)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ReferenceFailure("Could not remove your OpenAlex API key from Keychain. Try again.")
        }
    }
}

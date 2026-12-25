import Foundation

enum StorageLocation {
    static let preference = "storage.dataDirectory"
    static let pendingPreference = "storage.pendingDataDirectory"
    static let machinePreference = "storage.searchMachine"
    static let texSettingsFolder = "TeXSettings"
    static let shelterFolder = "Shelter"
    static let overleafMarksFolder = "OverleafEditMarks"
    static var support: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("local.remile.app") }
    static func root(defaults: UserDefaults = .standard) -> URL {
        defaults.string(forKey: preference).flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil } ?? support
    }
    static func requireAvailable(defaults: UserDefaults = .standard) throws {
        guard defaults.string(forKey: preference) != nil else { return }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root(defaults: defaults).path, isDirectory: &directory), directory.boolValue,
              FileManager.default.fileExists(atPath: root(defaults: defaults).appendingPathComponent("remile-storage.json").path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "Reconnect the drive containing your remile storage."])
        }
    }
    static var search: URL { support.appendingPathComponent("Search/library-local.sqlite") }
    static var legacyLocalSearch: URL { support.appendingPathComponent("Search/library-v1.sqlite") }
    static func legacySharedSearch(defaults: UserDefaults = .standard) -> URL? {
        guard defaults.string(forKey: preference) != nil,
              let machine = defaults.string(forKey: machinePreference).flatMap(UUID.init(uuidString:)) else { return nil }
        return root(defaults: defaults).appendingPathComponent("Search/" + machine.uuidString + "/library-v1.sqlite")
    }
    static func machineID(defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: machinePreference).flatMap(UUID.init(uuidString:)) { return id.uuidString }
        let id = UUID().uuidString
        defaults.set(id, forKey: machinePreference)
        return id
    }
}

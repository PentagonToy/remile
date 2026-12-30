import Foundation

enum ShelterStorage {
    static let vaultPreference = "extensions.obsidian.vault"
    static let vaultBookmarkPreference = "extensions.obsidian.vaultBookmark"
    // Obsidian Sync excludes dotfiles. Keep the marker in its default Markdown sync set.
    static let markerName = "Remile Shelter Vault.md"
    private static let markerText = Data("This folder is managed by remile Shelter.\n".utf8)

    private static let unmarkedFolder = Failure(
        "The remile folder has no valid Shelter marker. Wait for sync, or rename the folder if you created it yourself."
    )

    static func linkedVault(defaults: UserDefaults = .standard) -> URL? {
        guard let path = defaults.string(forKey: vaultPreference), path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func bookmarkedVault(defaults: UserDefaults = .standard) -> URL? {
        guard let data = defaults.data(forKey: vaultBookmarkPreference),
              let selected = StorageFileAccess.resolveFolderBookmark(data),
              let linked = linkedVault(defaults: defaults),
              selected.resolvingSymlinksInPath().standardizedFileURL.path == linked.standardizedFileURL.path else { return nil }
        return selected
    }

    static func folder(defaults: UserDefaults = .standard) -> URL {
        if let vault = linkedVault(defaults: defaults) {
            return vault.appendingPathComponent("remile", isDirectory: true)
        }
        return StorageLocation.root(defaults: defaults).resolvingSymlinksInPath()
            .appendingPathComponent(StorageLocation.shelterFolder, isDirectory: true)
    }

    static func requireAvailable(defaults: UserDefaults = .standard) throws {
        if linkedVault(defaults: defaults) != nil {
            let target = folder(defaults: defaults)
            guard try isDirectory(target) else {
                throw Failure("Reconnect the Obsidian vault containing your Shelter notes.")
            }
            guard try hasMarker(in: target) else { throw unmarkedFolder }
        } else {
            try StorageLocation.requireAvailable(defaults: defaults)
        }
    }

    static func prepareLink(to selected: URL, defaults: UserDefaults = .standard) throws -> URL {
        let accessingSelected = selected.startAccessingSecurityScopedResource()
        defer { if accessingSelected { selected.stopAccessingSecurityScopedResource() } }
        let previous = bookmarkedVault(defaults: defaults)
        let accessingPrevious = previous?.startAccessingSecurityScopedResource() == true
        defer { if accessingPrevious { previous?.stopAccessingSecurityScopedResource() } }
        let vault = selected.resolvingSymlinksInPath().standardizedFileURL
        let target = vault.appendingPathComponent("remile", isDirectory: true)
        let original = folder(defaults: defaults).standardizedFileURL
        guard try isDirectory(vault) else { throw Failure("Choose an existing Obsidian vault folder.") }
        guard target.path == original.path ||
              (!target.path.hasPrefix(original.path + "/") && !original.path.hasPrefix(target.path + "/")) else {
            throw Failure("Choose an Obsidian vault outside your current Shelter folder.")
        }
        if try isDirectory(target) {
            guard try hasMarker(in: target) else { throw unmarkedFolder }
            return vault
        }
        if linkedVault(defaults: defaults) != nil { try requireAvailable(defaults: defaults) }

        let manager = FileManager.default
        let stage = vault.appendingPathComponent(".remile-shelter-" + UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: stage) }
        if try isDirectory(original) { try manager.copyItem(at: original, to: stage) }
        else { try manager.createDirectory(at: stage, withIntermediateDirectories: false) }
        var marker = stage.appendingPathComponent(markerName, isDirectory: false)
        if try !hasMarker(in: stage) {
            try markerText.write(to: marker, options: .withoutOverwriting)
        }
        var attributes = URLResourceValues()
        attributes.isHidden = true
        try? marker.setResourceValues(attributes)
        try manager.moveItem(at: stage, to: target)
        return vault
    }

    private static func hasMarker(in folder: URL) throws -> Bool {
        let url = folder.appendingPathComponent(markerName, isDirectory: false)
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  values.fileSize == markerText.count else { return false }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            return try file.read(upToCount: markerText.count + 1) == markerText
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        }
    }

    private static func isDirectory(_ url: URL) throws -> Bool {
        do {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw Failure("Shelter needs an ordinary folder at “\(url.lastPathComponent)”.")
            }
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
}

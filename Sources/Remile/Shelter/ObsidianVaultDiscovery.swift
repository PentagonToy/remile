import Foundation

enum ObsidianVaultDiscovery {
    private struct Registry: Decodable {
        let vaults: [String: Entry]
    }

    private struct Entry: Decodable {
        let path: String
        let ts: Double?
        let open: Bool?
    }

    static func suggestedVault() -> URL? {
        let files = FileManager.default
        let applicationSupport = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let registry = applicationSupport.appendingPathComponent("obsidian/obsidian.json")
        let icloud = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/iCloud~md~obsidian/Documents")
        let documents = files.urls(for: .documentDirectory, in: .userDomainMask)
        return suggestedVault(registry: registry, fallbackParents: [icloud] + documents)
    }

    static func suggestedVault(registry: URL, fallbackParents: [URL]) -> URL? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        if let values = try? registry.resourceValues(forKeys: keys), values.isRegularFile == true,
           let size = values.fileSize, size <= 512_000,
           let handle = try? FileHandle(forReadingFrom: registry) {
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 512_001), data.count <= 512_000,
               let registered = try? JSONDecoder().decode(Registry.self, from: data) {
                let candidates = registered.vaults.values.sorted {
                    if ($0.open == true) != ($1.open == true) { return $0.open == true }
                    if ($0.ts ?? 0) != ($1.ts ?? 0) { return ($0.ts ?? 0) > ($1.ts ?? 0) }
                    return $0.path < $1.path
                }
                for entry in candidates where entry.path.hasPrefix("/") {
                    let url = URL(fileURLWithPath: entry.path, isDirectory: true)
                    if isDirectory(url) { return url }
                }
            }
        }

        for parent in fallbackParents {
            let children = (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey],
                                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants])) ?? []
            if let vault = children.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
                .first(where: { isDirectory($0) && isDirectory($0.appendingPathComponent(".obsidian")) }) {
                return vault
            }
        }
        return nil
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}

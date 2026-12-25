import Foundation

/// A Mac publishes only its own catalogue. Git worktrees and credentials stay outside the shared folder.
enum SharedOverleafCatalogue {
    struct Profile: Codable, Equatable, Sendable {
        let account: OverleafLibrary.Account
        var projects: [OverleafWebClient.Project]
        var catalogueUpdated: Date? = nil
    }

    private static let maximumFileBytes = 8 * 1024 * 1024

    static func exchange(_ profiles: [Profile], in directory: URL, machine: String) throws -> [Profile] {
        let manager = FileManager.default
        let current = directory.appendingPathComponent(machine + ".json")
        if !profiles.isEmpty || manager.fileExists(atPath: current.path) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(profiles)
            let previousSize = try? current.resourceValues(forKeys: [.fileSizeKey]).fileSize
            let previous = previousSize == data.count ? try? Data(contentsOf: current) : nil
            if data.count <= maximumFileBytes, previous != data {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: current, options: .atomic)
            }
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard manager.fileExists(atPath: directory.path) else { return [] }
        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        let peers = files.compactMap { file -> (URL, Date)? in
            guard file.lastPathComponent != current.lastPathComponent, file.pathExtension == "json",
                  UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
                  let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true, values.isSymbolicLink != true,
                  (values.fileSize ?? Int.max) <= maximumFileBytes else { return nil }
            return (file, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        var profilesByID: [UUID: Profile] = [:]
        var order: [UUID] = []
        for (file, _) in peers {
            guard let data = try? StoragePaths.readDocument(file), data.count <= maximumFileBytes,
                  let decoded = try? JSONDecoder().decode([Profile].self, from: data) else { continue }
            for profile in decoded {
                let id = profile.account.id
                guard var current = profilesByID[id] else {
                    profilesByID[id] = profile
                    order.append(id)
                    continue
                }
                if let updated = profile.catalogueUpdated, updated > (current.catalogueUpdated ?? .distantPast) {
                    profilesByID[id] = profile
                } else if profile.catalogueUpdated == nil, current.catalogueUpdated == nil {
                    var existing = Set(current.projects.map(\.id))
                    current.projects += profile.projects.filter { existing.insert($0.id).inserted }
                    profilesByID[id] = current
                }
            }
        }
        return order.compactMap { profilesByID[$0] }
    }

    static func portableProjects(_ projects: [OverleafWebClient.Project]) -> [OverleafWebClient.Project] {
        projects.compactMap { project in
            guard let id = OverleafProjectID.parse(project.id) else { return nil }
            return .init(id: id, name: project.name, tags: project.tags, tagsLoaded: project.tagsLoaded, trashed: project.trashed)
        }
    }
}

import Foundation

struct TeXSharedGroups: Sendable {
    typealias Group = TeXCollections.Group
    let storage: URL
    let machine: String
    let key: String

    init?(root: URL, overleafID: String?, storage: URL = StorageLocation.root(),
          machine: String = StorageLocation.machineID(), home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.storage = storage
        self.machine = machine
        if let overleafID {
            key = SourceDigest.sha256("overleaf.com/" + overleafID.lowercased())
            return
        }
        let path = root.standardizedFileURL.path
        let library = home.appendingPathComponent("Library")
        for (prefix, base) in [("icloud", library.appendingPathComponent("Mobile Documents")),
                               ("cloud", library.appendingPathComponent("CloudStorage")), ("storage", storage)] {
            let start = base.standardizedFileURL.path + "/"
            if path.hasPrefix(start) {
                key = SourceDigest.sha256(prefix + "/" + String(path.dropFirst(start.count)))
                return
            }
        }
        return nil
    }

    typealias Snapshot = TeXSharedStore<[Group]>.Snapshot
    var store: TeXSharedStore<[Group]> { topic("groups") }
    var file: URL { store.file }
    func topic<Value: Codable & Equatable & Sendable>(_ name: String) -> TeXSharedStore<Value> {
        TeXSharedStore(storage: storage, machine: machine, key: key + "-" + name)
    }

    private static func content(_ groups: [Group]) -> [Group] {
        groups.map { var group = $0; group.expanded = true; return group }
    }

    func refresh(local: [Group]) throws -> Snapshot? {
        let best = try store.refresh(local: local.isEmpty ? nil : Self.content(local))
        if let best {
            var parents: [UUID: UUID] = [:]
            let ids = Set(best.value.map(\.id))
            guard ids.count == best.value.count else { throw TeXSharedError.unavailable }
            for group in best.value {
                if let parent = group.parent { parents[group.id] = parent }
                for path in group.paths where path.hasPrefix("/") || path.split(separator: "/").contains("..") {
                    throw TeXSharedError.unavailable
                }
            }
            for group in best.value {
                var visited = Set<UUID>()
                var next = group.parent
                while let id = next {
                    guard ids.contains(id), visited.insert(id).inserted else { throw TeXSharedError.unavailable }
                    next = parents[id]
                }
            }
        }
        return best
    }

    func save(_ groups: [Group], expected: Snapshot?) throws -> Snapshot {
        try store.save(Self.content(groups), expected: expected)
    }
}

enum TeXSharedError {
    static let unavailable = TeXFileSystem.Failure(errorDescription: "Wait for remile storage to sync and try again.")
}

/// Each Mac publishes its own snapshot. Logical revisions survive clock skew and deletions.
struct TeXSharedStore<Value: Codable & Equatable & Sendable>: Sendable {
    let storage: URL
    let machine: String
    let key: String
    struct Snapshot: Codable, Equatable, Sendable {
        let revision: Int
        let value: Value
    }
    private var directory: URL { storage.appendingPathComponent(StorageLocation.texSettingsFolder).appendingPathComponent(key) }
    var file: URL { directory.appendingPathComponent(machine + ".json") }
    private func latest() throws -> Snapshot? {
        let manager = FileManager.default
        guard !machine.isEmpty, !machine.contains("/"), !key.contains("/") else { throw TeXSharedError.unavailable }
        guard storage.path == StorageLocation.support.path ||
                manager.fileExists(atPath: storage.appendingPathComponent("remile-storage.json").path) else { throw TeXSharedError.unavailable }
        let files: [URL]
        do { files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        var best: Snapshot?
        var conflict = false
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if url.lastPathComponent.hasSuffix(".json.icloud") {
                try? manager.startDownloadingUbiquitousItem(at: url.deletingLastPathComponent().appendingPathComponent(String(url.deletingPathExtension().lastPathComponent.dropFirst())))
                throw TeXSharedError.unavailable
            }
            guard url.pathExtension == "json" else { continue }
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
                .ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey])
            if StoragePaths.isPlaceholder(url) || values.ubiquitousItemDownloadingStatus == .downloaded {
                try? manager.startDownloadingUbiquitousItem(at: url)
                throw TeXSharedError.unavailable
            }
            guard values.isRegularFile == true, values.isSymbolicLink != true, values.ubiquitousItemHasUnresolvedConflicts != true,
                  (values.fileSize ?? Int.max) < 2_000_000 else { throw TeXSharedError.unavailable }
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
            guard snapshot.revision >= 0, snapshot.revision < Int.max - 1 else { throw TeXSharedError.unavailable }
            if snapshot.revision > (best?.revision ?? -1) {
                best = snapshot
                conflict = false
            } else if let best, best.revision == snapshot.revision, best.value != snapshot.value, best.revision > 0 {
                conflict = true
            }
        }
        guard !conflict else { throw TeXSharedError.unavailable }
        return best
    }

    private func publish(_ snapshot: Snapshot) throws {
        let data = try JSONEncoder().encode(snapshot)
        guard data.count < 2_000_000 else { throw TeXSharedError.unavailable }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file, options: snapshot.revision == 0 ? .withoutOverwriting : .atomic)
        guard try Data(contentsOf: file) == data else { throw TeXSharedError.unavailable }
    }

    func refresh(local: Value?) throws -> Snapshot? {
        if let snapshot = try latest() { return snapshot }
        guard let local else { return nil }
        let initial = Snapshot(revision: 0, value: local)
        try publish(initial)
        return initial
    }

    func save(_ value: Value, expected: Snapshot?) throws -> Snapshot {
        guard try latest() == expected else { throw TeXSharedError.unavailable }
        let snapshot = Snapshot(revision: (expected?.revision ?? 0) + 1, value: value)
        try publish(snapshot)
        return snapshot
    }
}

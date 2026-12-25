import Foundation

/// Private recovery data outside the project worktree; no cookies or Git tokens.
enum OverleafLiveJournal {
    static func checkpoint(for key: OverleafLive.Key, under directory: URL) -> URL {
        directory.appendingPathComponent(key.profile.uuidString).appendingPathComponent(key.project).appendingPathComponent(key.document + ".json")
    }
    static func save(_ checkpoint: OverleafLive.Checkpoint, to file: URL) throws {
        try checkpoint.validate()
        let manager = FileManager.default, folder = file.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { throw OverleafLive.Failure.invalidCheckpoint }
        if manager.fileExists(atPath: file.path) {
            if try load(from: file, for: checkpoint.key) == checkpoint { return }
        }
        let data = try JSONEncoder().encode(checkpoint)
        guard data.count <= 16_000_000 else { throw OverleafLive.Failure.invalidCheckpoint }
        try data.write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    static func load(from file: URL, for key: OverleafLive.Key) throws -> OverleafLive.Checkpoint {
        let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        let limit = 16_000_000
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              (attributes.fileSize ?? Int.max) <= limit else { throw OverleafLive.Failure.invalidCheckpoint }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw OverleafLive.Failure.invalidCheckpoint }
        let saved = try JSONDecoder().decode(OverleafLive.Checkpoint.self, from: data)
        try saved.validate()
        guard saved.key == key else { throw OverleafSource.Failure.invalidIdentity }
        return saved
    }
}

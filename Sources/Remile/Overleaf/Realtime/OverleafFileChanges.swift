import Foundation

/// A pending file operation survives reopening the working copy.
struct OverleafFileChanges {
    struct Change: Codable, Equatable, Sendable {
        let before: String
        let after: String?

        func matchesLocal(_ digest: String?) -> Bool { after == digest }

        enum Decision: Equatable { case confirmed, send, conflict }
        func compare(remote: String?) -> Decision {
            if after == remote { return .confirmed }
            return before == remote ? .send : .conflict
        }
    }

    struct Review: Equatable, Sendable {
        let path: String
        let entity: String
        let local: Data?
        let overleaf: Data
        let queued: Change?

        func fingerprint() async throws -> (revision: String, local: String?, overleaf: String) {
            let worker = Task.detached(priority: .utility) {
                let localDigest = try local.map(OverleafLiveAttachmentScan.digest)
                let remoteDigest = try OverleafLiveAttachmentScan.digest(overleaf)
                let parts = [path, entity, localDigest ?? "-", remoteDigest, queued?.before ?? "-", queued?.after ?? "-"]
                let revision = SourceDigest.sha256(parts.map { "\($0.utf8.count):\($0)" }.joined())
                return (revision, localDigest, remoteDigest)
            }
            return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        }
    }

    struct Resolution: Codable, Equatable, Sendable {
        enum Copy: String, Codable, Sendable { case local, overleaf }
        let path: String
        let revision: String
        let keep: Copy
    }

    struct ResolutionResult {
        var applied: [String] = []
        var failedPath: String?
        var error: String?
    }

    static func localContents(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              url.resolvingSymlinksInPath() == url.standardizedFileURL,
              (values.fileSize ?? Int.max) <= OverleafSourceFiles.fileLimit else {
            throw OverleafSourceFiles.Failure.stale
        }
        return try Data(contentsOf: url)
    }

    private static func journal(_ root: URL) throws -> URL {
        try TeXFileSystem.url(".git/remile-live-file-changes.json", root: root)
    }

    static func read(_ root: URL) throws -> [String: Change] {
        let file = try journal(root)
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? Int.max) <= 8_000_000 else {
            throw OverleafSourceFiles.Failure.invalid
        }
        let changes = try JSONDecoder().decode([String: Change].self, from: Data(contentsOf: file))
        guard changes.keys.allSatisfy(OverleafSourceFiles.validPath) else { throw OverleafSourceFiles.Failure.invalid }
        return changes
    }

    static func set(_ change: Change?, at path: String, root: URL) throws {
        guard OverleafSourceFiles.validPath(path) else { throw OverleafSourceFiles.Failure.invalid }
        var changes = try read(root)
        changes[path] = change
        let file = try journal(root)
        if changes.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        } else {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(changes).write(to: file, options: .atomic)
        }
    }
}

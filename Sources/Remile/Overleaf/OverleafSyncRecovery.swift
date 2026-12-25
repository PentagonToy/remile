import Foundation

/// One resumable operation per project. Receipts reference Git objects, never duplicate document bodies.
enum OverleafSyncRecovery {
    static let byteLimit = 256 * 1024 * 1024
    static let retainedReferences = 3
    static let pendingReference = "refs/remile/git-pending"
    private struct Receipt: Codable {
        let version: Int
        let connection: UUID
        let root: String
        let branch: String
        let originalHead: String
        let remoteHead: String
        let localHead: String
        let head: String
        let fingerprint: String
    }
    static func stage(_ connection: OverleafConnection, recovery: URL) -> URL {
        recovery.appendingPathComponent(connection.id.uuidString.lowercased() + ".work", isDirectory: true)
    }
    private static func receipt(_ connection: OverleafConnection, recovery: URL) -> URL {
        recovery.appendingPathComponent(connection.id.uuidString.lowercased() + ".json")
    }
    static func reference() -> String {
        "refs/remile/git-recovery/" + String(Int64(Date().timeIntervalSince1970 * 1000)) + "-" + UUID().uuidString.lowercased()
    }
    static func save(_ prepared: OverleafGitSync.Prepared) throws {
        let review = prepared.review
        let value = Receipt(version: 1, connection: review.connection.id,
                            root: SourceDigest.sha256(review.root.resolvingSymlinksInPath().path), branch: review.connection.branch,
                            originalHead: prepared.originalHead, remoteHead: review.remoteHead, localHead: prepared.localHead,
                            head: prepared.head, fingerprint: review.fingerprint)
        let url = receipt(review.connection, recovery: review.stage.deletingLastPathComponent())
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
    /// Consume the already confirmed remote without another network request or
    /// another preparation. The receipt advances before the editor can install it.
    static func incorporatingConfirmedRemote(_ prepared: OverleafGitSync.Prepared, head: String) throws -> OverleafGitSync.Prepared {
        if head == prepared.head { return prepared }
        let review = prepared.review
        guard validObject(head), try OverleafGit.head(review.root) == prepared.originalHead,
              try OverleafGitSync.containsPublication(prepared, at: head) else {
            throw invalid()
        }
        // Seed blob identity from the previous immutable tree. Unchanged large
        // attachments keep their existing Data storage during this transition.
        var objects: [String: Data] = [:]
        let listing = try OverleafGit.run(["ls-tree", "-rlz", "--full-tree", prepared.head], at: review.stage).text
        for row in listing.split(separator: "\0") {
            try Task.checkCancellation()
            let parts = row.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { throw invalid() }
            let fields = parts[0].split(separator: " ")
            guard fields.count == 4, validObject(String(fields[2])), let size = Int(fields[3]) else { throw invalid() }
            if let bytes = prepared.files[String(parts[1])], bytes.count == size { objects[String(fields[2])] = bytes }
        }
        let result = try files(head, at: review.stage, objects: &objects)
        // Cleanup can already have moved the pending ref to a recovery ref.
        let latest = OverleafGitSync.Prepared(review: review, files: result, head: head, originalHead: prepared.originalHead,
                                             localHead: prepared.localHead, recovery: prepared.recovery, resumed: prepared.resumed)
        _ = try OverleafGit.run(["update-ref", "refs/remile/prepared", head], at: review.stage)
        try save(latest)
        return latest
    }
    static func resume(_ connection: OverleafConnection, root: URL, recovery: URL, transport: String?) throws -> OverleafGitSync.Prepared? {
        let url = receipt(connection, recovery: recovery)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
        guard attributes.isSymbolicLink != true, attributes.isRegularFile == true, (attributes.fileSize ?? Int.max) <= 8192 else { throw invalid() }
        let data = try Data(contentsOf: url)
        guard data.count <= 8192, let saved = try? JSONDecoder().decode(Receipt.self, from: data),
              saved.version == 1, saved.connection == connection.id, saved.branch == connection.branch,
              saved.root == SourceDigest.sha256(root.resolvingSymlinksInPath().path),
              [saved.originalHead, saved.remoteHead, saved.localHead, saved.head].allSatisfy(validObject) else { throw invalid() }
        let stage = stage(connection, recovery: recovery)
        let properties = try stage.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard properties.isSymbolicLink != true, properties.isDirectory == true else { throw invalid() }
        let currentHead = try OverleafGit.head(root)
        guard currentHead == saved.originalHead || currentHead == saved.head else { throw invalid() }
        // Git objects are immutable. Share identical bytes only within this resume, never in a persistent cache.
        var objects: [String: Data] = [:]
        let base = try files(saved.localHead, at: root, objects: &objects)
        let result = try files(saved.head, at: stage, objects: &objects)
        let paths = Set(base.keys).union(result.keys).filter { base[$0] != result[$0] }
        // A completed source install may have happened before the app stopped. Reconcile is idempotent.
        let changes = paths.sorted().map { OverleafGit.Change(path: $0, local: "", remote: "", result: "", conflict: false) }
        let review = OverleafGit.Review(connection: connection, root: root, stage: stage, fingerprint: saved.fingerprint,
                                       remoteHead: saved.remoteHead, transport: transport ?? connection.remote,
                                       changes: changes, localChanges: true, localFiles: base)
        return .init(review: review, files: result, head: saved.head, originalHead: currentHead, localHead: saved.localHead, recovery: stage, resumed: true)
    }
    private static func validObject(_ value: String) -> Bool {
        (value.count == 40 || value.count == 64) && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func invalid() -> OverleafGitSync.ReviewRequired {
        .init("Sync recovery needs review. Your local files and recovery copy are kept.")
    }
    private static func files(_ commit: String, at root: URL, objects: inout [String: Data]) throws -> [String: Data] {
        let listing = try OverleafGit.run(["ls-tree", "-rlz", "--full-tree", commit], at: root).text
        var entries: [(path: String, id: String, size: Int)] = []
        var total = 0, names = Set<String>()
        for row in listing.split(separator: "\0") {
            try Task.checkCancellation()
            let parts = row.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw invalid() }
            let fields = parts[0].split(separator: " "), path = String(parts[1])
            guard fields.count == 4, ["100644", "100755"].contains(String(fields[0])), fields[1] == "blob", validObject(String(fields[2])),
                  let size = Int(fields[3]), size >= 0 else { throw invalid() }
            if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            guard size <= OverleafSourceFiles.fileLimit, entries.count < 10_000, OverleafSourceFiles.validPath(path),
                  names.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw invalid() }
            total += size
            guard total <= OverleafSourceFiles.byteLimit else { throw invalid() }
            entries.append((path, String(fields[2]), size))
        }

        var batch: [(id: String, size: Int)] = [], batchSize = 0, requested = Set<String>()
        for entry in entries where objects[entry.id] == nil && requested.insert(entry.id).inserted {
            // Leave room under the Git runner's 32 MiB output limit for batch headers.
            if batchSize + entry.size > OverleafSourceFiles.fileLimit {
                try readBlobs(batch, at: root, into: &objects)
                batch.removeAll(keepingCapacity: true)
                batchSize = 0
            }
            batch.append((entry.id, entry.size))
            batchSize += entry.size
        }
        try readBlobs(batch, at: root, into: &objects)

        return try Dictionary(uniqueKeysWithValues: entries.map { entry in
            guard let bytes = objects[entry.id], bytes.count == entry.size else { throw invalid() }
            return (entry.path, bytes)
        })
    }

    private static func readBlobs(_ batch: [(id: String, size: Int)], at root: URL, into objects: inout [String: Data]) throws {
        guard !batch.isEmpty else { return }
        let input = Data((batch.map(\.id).joined(separator: "\n") + "\n").utf8)
        let data = try OverleafGit.run(["cat-file", "--batch"], at: root, input: input).data
        var cursor = data.startIndex
        for entry in batch {
            try Task.checkCancellation()
            let header = Data((entry.id + " blob " + String(entry.size) + "\n").utf8)
            let start = cursor + header.count, end = start + entry.size
            guard end < data.endIndex, data[cursor..<start].elementsEqual(header), data[end] == 10 else { throw invalid() }
            objects[entry.id] = data.subdata(in: start..<end)
            cursor = end + 1
        }
        guard cursor == data.endIndex else { throw invalid() }
    }
    static func finish(_ prepared: OverleafGitSync.Prepared) throws {
        try finishReviewed(prepared.review.connection, root: prepared.review.root, recovery: prepared.recovery.deletingLastPathComponent())
    }
    static func finishReviewed(_ connection: OverleafConnection, root: URL, recovery: URL) throws {
        let url = receipt(connection, recovery: recovery)
        let stage = stage(connection, recovery: recovery)
        let pending = try OverleafGit.run(["rev-parse", "--verify", pendingReference], at: root, allowFailure: true)
        let manager = FileManager.default
        let hasReceipt = manager.fileExists(atPath: url.path)
        let hasStage = manager.fileExists(atPath: stage.path)
        guard pending.status == 0 || hasReceipt || hasStage else { return }
        let head = pending.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if pending.status == 0, validObject(head) {
            let commands = "start\ncreate " + reference() + " " + head + "\ndelete " + pendingReference + " " + head + "\nprepare\ncommit\n"
            _ = try OverleafGit.run(["update-ref", "--stdin"], at: root, input: Data(commands.utf8))
        }
        // Remove the receipt first: a crash during cleanup leaves only a reproducible preparation.
        if hasReceipt { try manager.removeItem(at: url) }
        if hasStage { try manager.removeItem(at: stage) }
        try trimReferences(at: root)
    }
    static func isManagedReference(_ name: String) -> Bool {
        let prefix = "refs/remile/git-recovery/"
        guard name.hasPrefix(prefix) else { return false }
        let suffix = name.dropFirst(prefix.count)
        return suffix.count == 50 && Int64(suffix.prefix(13)) != nil && UUID(uuidString: String(suffix.dropFirst(14))) != nil
    }
    static func trimReferences(at root: URL) throws {
        let prefix = "refs/remile/git-recovery/"
        let rows = try OverleafGit.run(["for-each-ref", "--format=%(refname) %(objectname)", prefix], at: root).text.split(separator: "\n")
        let references = rows.compactMap { row -> (String, String)? in
            let fields = row.split(separator: " ")
            guard fields.count == 2, isManagedReference(String(fields[0])), validObject(String(fields[1])) else { return nil }
            return (String(fields[0]), String(fields[1]))
        }.sorted { left, right in
            func timestamp(_ name: String) -> Int64 { Int64(name.dropFirst(prefix.count).prefix(13)) ?? 0 }
            let a = timestamp(left.0), b = timestamp(right.0)
            return a == b ? left.0 > right.0 : a > b
        }
        let stale = references.dropFirst(retainedReferences)
        guard !stale.isEmpty else { return }
        let commands = "start\n" + stale.map { "delete " + $0.0 + " " + $0.1 + "\n" }.joined() + "prepare\ncommit\n"
        _ = try OverleafGit.run(["update-ref", "--stdin"], at: root, input: Data(commands.utf8))
    }
    static func checkCapacity(root: URL, recovery: URL) throws {
        // Count logical bytes, including private Git files. No file bodies are loaded or cached.
        func size(_ folder: URL, hidden: Bool) throws -> Int {
            guard FileManager.default.fileExists(atPath: folder.path) else { return 0 }
            var failure: Error?
            guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey], options: hidden ? [] : [.skipsHiddenFiles], errorHandler: { _, error in failure = error; return false }) else { throw invalid() }
            var total = 0, count = 0
            for case let file as URL in walker {
                try Task.checkCancellation(); count += 1
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isSymbolicLink != true, count <= 50_000 else { throw invalid() }
                if values.isRegularFile == true { total += values.fileSize ?? byteLimit }
                if total > byteLimit { break }
            }
            if let failure { throw failure }
            return total
        }
        guard try size(recovery, hidden: true) + size(root, hidden: false) <= byteLimit else {
            throw OverleafGitSync.ReviewRequired("Recovery space is full. Finish or review the pending sync before starting another. Your files are kept.")
        }
    }
}

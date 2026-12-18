import Foundation

/// Git owns transport. Private snapshots own recovery; the editor never undergoes a pull/reset.
enum OverleafGitSync {
    private static let recentPublication = "refs/remile/last-publication"
    private static let publicationRecoveryWindow: TimeInterval = 120
    struct ReviewRequired: LocalizedError {
        let errorDescription: String?
        let retryAfterEditing: Bool
        init(_ message: String, retryAfterEditing: Bool = false) { errorDescription = message; self.retryAfterEditing = retryAfterEditing }
    }
    struct RemoteAdvanced: LocalizedError {
        let head: String
        let errorDescription: String? = "Overleaf changed during sync. Your work is kept and sync will retry."
    }
    struct OlderSnapshot: LocalizedError {
        var errorDescription: String? { "This edit matches an older Overleaf version. Review changes before syncing. Your work is kept." }
    }
    struct Prepared: Sendable {
        let review: OverleafGit.Review
        let files: [String: Data]
        let head: String
        let originalHead: String
        let localHead: String
        let recovery: URL
        var resumed = false
    }
    private static func verifiedReference(_ connection: OverleafConnection) -> String {
        "refs/remile/verified-overleaf/" + connection.id.uuidString.lowercased()
    }

    static func verifiedBase(_ connection: OverleafConnection, at root: URL, transport: String? = nil) throws -> String? {
        let head = try OverleafGit.head(root)
        let branch = try OverleafGit.run(["symbolic-ref", "--quiet", "HEAD"], at: root, allowFailure: true)
        guard branch.text.trimmingCharacters(in: .whitespacesAndNewlines) == "refs/heads/" + connection.branch else { return nil }
        let verified = try OverleafGit.run(["rev-parse", "--verify", verifiedReference(connection)], at: root, allowFailure: true)
        if verified.status == 0 { return verified.text.trimmingCharacters(in: .whitespacesAndNewlines) == head ? head : nil }
        // Earlier versions retained confirmed publications for the checkout's configured remote.
        let origin = try OverleafGit.run(["config", "--get", "remote.origin.url"], at: root, allowFailure: true)
        guard origin.status == 0, origin.text.trimmingCharacters(in: .newlines) == (transport ?? connection.remote) else { return nil }
        let publication = try OverleafGit.run(["rev-parse", "--verify", recentPublication], at: root, allowFailure: true)
        return publication.status == 0 && publication.text.trimmingCharacters(in: .whitespacesAndNewlines) == head ? head : nil
    }

    private static func rememberVerifiedBase(_ prepared: Prepared) throws {
        let review = prepared.review
        let command = "verify HEAD \(prepared.head)\nupdate \(verifiedReference(review.connection)) \(prepared.head)\n"
        let result = try OverleafGit.run(["update-ref", "--stdin"], at: review.root, allowFailure: true, input: Data(command.utf8))
        guard result.status == 0 else { throw OverleafGit.SnapshotChanged() }
    }

    private static func canReprepare(from previous: String, to current: String, at root: URL) throws -> Bool {
        try OverleafGit.run(["merge-base", "--is-ancestor", previous, current], at: root, allowFailure: true).status == 0
            || OverleafGit.sameTree(previous, current, at: root)
    }

    /// Reprepare once when the remote advances or pending local work changes.
    static func synchronise(_ connection: OverleafConnection, root: URL, recovery: URL, transport: String? = nil,
                            allowPush: Bool = true, verifiedBase: String? = nil, rejecting: OverleafReviewSnapshot.Change? = nil,
                            recovered: ((OverleafDraft.Recovery) -> Void)? = nil,
                            record: OverleafGit.RecordTransfer? = nil) throws -> (prepared: Prepared, remoteChanged: Bool) {
        var fetchedRemote: String?
        for attempt in 0..<2 {
            try Task.checkCancellation()
            let canPublish = try allowPush || (verifiedBase != nil && OverleafGit.head(root) == verifiedBase)
            let prepared: Prepared
            do {
                prepared = try prepare(connection, root: root, recovery: recovery, transport: transport,
                                       fetchedRemote: fetchedRemote, mergeOverlappingText: canPublish, rejecting: rejecting,
                                       recovered: recovered, record: record)
            } catch is OverleafGit.SnapshotChanged where attempt == 0 {
                continue
            }
            if canPublish, !allowPush, prepared.originalHead != verifiedBase { throw OverleafGit.SnapshotChanged() }
            let remoteChanged = prepared.review.remoteHead != prepared.originalHead
            if prepared.review.changes.isEmpty && !prepared.resumed {
                if prepared.originalHead == prepared.head { try rememberVerifiedBase(prepared) }
                return (prepared, remoteChanged)
            }
            do {
                let confirmed = try confirmPublication(prepared, allowPush: canPublish, rejecting: rejecting,
                                                       recovered: recovered, record: record)
                return (try OverleafSyncRecovery.incorporatingConfirmedRemote(prepared, head: confirmed), remoteChanged || confirmed != prepared.head)
            }
            catch let error where error is RemoteAdvanced || error is OverleafGit.SnapshotChanged {
                guard attempt == 0 else { throw error }
                guard try OverleafGit.head(root) == prepared.originalHead else {
                    throw ReviewRequired("Local Git history changed during sync. Your work and recovery copy are kept.")
                }
                if let advanced = error as? RemoteAdvanced {
                    // Copy the commit already fetched during verification before discarding the private stage.
                    _ = try OverleafGit.run(["-c", "protocol.file.allow=always", "fetch", "--no-tags", prepared.review.stage.path, advanced.head], at: root)
                    fetchedRemote = advanced.head
                }
                // Retain the unconfirmed local snapshot before rebuilding from current files.
                try OverleafSyncRecovery.finish(prepared)
            }
        }
        throw OverleafGit.SnapshotChanged()
    }
    static func prepare(_ connection: OverleafConnection, root: URL, recovery: URL, transport: String? = nil,
                        fetchedRemote: String? = nil, mergeOverlappingText: Bool = false,
                        rejecting: OverleafReviewSnapshot.Change? = nil,
                        recovered: ((OverleafDraft.Recovery) -> Void)? = nil, record: OverleafGit.RecordTransfer? = nil) throws -> Prepared {
        try Task.checkCancellation()
        if let pending = try OverleafSyncRecovery.resume(connection, root: root, recovery: recovery, transport: transport) { return pending }
        let stage = OverleafSyncRecovery.stage(connection, recovery: recovery)
        // No push can occur before the receipt exists. An interrupted preparation is reproducible from the root.
        if FileManager.default.fileExists(atPath: stage.path) { try FileManager.default.removeItem(at: stage) }
        let originalHead = try OverleafGit.head(root)
        let review = try OverleafGit.prepare(connection, root: root, reviewRoot: recovery, transport: transport,
                                             includeContents: false, stageDirectory: stage, fetchedRemote: fetchedRemote, record: record)
        if review.changes.isEmpty {
            let prepared = Prepared(review: review, files: [:], head: review.remoteHead, originalHead: originalHead, localHead: originalHead, recovery: recovery)
            if FileManager.default.fileExists(atPath: review.stage.path) {
                guard try OverleafGit.head(root) == originalHead else { throw ReviewRequired("Local Git history changed. Review changes before syncing.") }
                guard try OverleafGit.fingerprint(root) == review.fingerprint else { throw OverleafGit.SnapshotChanged() }
                // History-only remote commits need no source install or outgoing push.
                try advanceLocalBase(prepared)
                try FileManager.default.removeItem(at: review.stage)
            }
            return prepared
        }
        if review.remoteHead != originalHead {
            let last = try OverleafGit.run(["show", "-s", "--format=%H %ct", recentPublication], at: root, allowFailure: true)
            let fields = last.text.split(whereSeparator: \.isWhitespace)
            if last.status == 0, fields.count == 2, let time = TimeInterval(fields[1]),
               Date().timeIntervalSince1970 - time <= publicationRecoveryWindow {
                try keepOverwrittenPublication(String(fields[0]), incoming: review.remoteHead, in: review, recovered: recovered)
            }
        }
        if review.localChanges {
            let localHead = try OverleafGit.head(review.stage)
            if try OverleafGit.restoresOlderTree(localHead, than: review.remoteHead, at: review.stage),
               try !isExactRejection(rejecting, localHead: localHead, originalHead: originalHead, review: review) {
                try FileManager.default.removeItem(at: review.stage)
                throw OlderSnapshot()
            }
        }
        try OverleafSyncRecovery.checkCapacity(root: root, recovery: recovery)
        for change in review.changes where change.conflict {
            let base = try source(":1:" + change.path, at: review.stage)
            let local = try source(":2:" + change.path, at: review.stage)
            let remote = try source(":3:" + change.path, at: review.stage)
            guard let base, let local, let remote else {
                throw ReviewRequired("Both sides changed “\(change.path)”. Review changes before syncing.", retryAfterEditing: true)
            }
            let merged: String
            if mergeOverlappingText, OverleafSourceFiles.source(change.path) {
                let result = try OverleafSourceText.mergePreferringRemote(base: base, local: local, remote: remote)
                if result.recovered, !result.text.utf8.elementsEqual(local.utf8) {
                    let draft = try OverleafDraft.keepRecoveryCopy(path: change.path, text: local, root: root)
                    recovered?(draft)
                }
                merged = result.text
            } else {
                guard let combined = try? OverleafSourceText.merge(base: base, local: local, remote: remote) else {
                    throw ReviewRequired("Both sides changed “\(change.path)”. Review changes before syncing.", retryAfterEditing: true)
                }
                merged = combined
            }
            try merged.write(to: TeXFileSystem.url(change.path, root: review.stage), atomically: true, encoding: .utf8)
            _ = try OverleafGit.run(["add", "--", change.path], at: review.stage)
        }
        let files = try OverleafSourceFiles.scan(review.stage)
        // Preserve the local snapshot and its history before creating a linear Overleaf commit.
        _ = try OverleafGit.run(["-c", "protocol.file.allow=always", "fetch", review.stage.path, "HEAD"], at: root)
        let local = try OverleafGit.run(["rev-parse", "FETCH_HEAD"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try OverleafGit.run(["update-ref", OverleafSyncRecovery.pendingReference, local], at: root)
        _ = try OverleafGit.run(["add", "--all"], at: review.stage)
        let tree = try OverleafGit.run(["write-tree"], at: review.stage).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteTree = try OverleafGit.run(["rev-parse", review.remoteHead + "^{tree}"], at: review.stage).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = tree == remoteTree ? review.remoteHead : try OverleafGit.run(["commit-tree", tree, "-p", review.remoteHead, "-m", "Update manuscript from remile."], at: review.stage).text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A lost push response is resolved by the next fetch. Keep this commit reachable meanwhile.
        _ = try OverleafGit.run(["update-ref", "refs/remile/prepared", head], at: review.stage)
        let prepared = Prepared(review: review, files: files, head: head, originalHead: originalHead, localHead: local, recovery: review.stage)
        try OverleafSyncRecovery.save(prepared)
        return prepared
    }
    @discardableResult static func publish(_ prepared: Prepared) throws -> Bool {
        try confirmPublication(prepared, record: nil) == prepared.head
    }
    static func finishMatchingReview(_ review: OverleafGit.Review, recovery: URL) throws {
        guard review.changes.isEmpty else { throw OverleafGit.SnapshotChanged() }
        let current = try OverleafGit.head(review.root)
        if review.fingerprint.isEmpty {
            guard current == review.remoteHead,
                  try OverleafGit.run(["status", "--porcelain", "--untracked-files=normal"], at: review.root).data.isEmpty
            else { throw OverleafGit.SnapshotChanged() }
        } else {
            guard try OverleafGit.fingerprint(review.root) == review.fingerprint else { throw OverleafGit.SnapshotChanged() }
            let prepared = Prepared(review: review, files: [:], head: review.remoteHead, originalHead: current,
                                    localHead: current, recovery: recovery)
            try advanceLocalBase(prepared)
        }
        try OverleafSyncRecovery.finishReviewed(review.connection, root: review.root, recovery: recovery)
    }

    static func advanceLocalBase(_ prepared: Prepared) throws {
        let root = prepared.review.root
        let branch = "refs/heads/" + prepared.review.connection.branch
        let checkedOut = try OverleafGit.run(["symbolic-ref", "--quiet", "HEAD"], at: root, allowFailure: true)
        guard checkedOut.text.trimmingCharacters(in: .newlines) == branch,
              try OverleafGit.run(["update-ref", "-m", "Confirm Overleaf sync", branch, prepared.head, prepared.originalHead], at: root, allowFailure: true).status == 0 else {
            throw ReviewRequired("Local Git history changed during sync. Your work and recovery copy are kept.")
        }
        // Update the index after advancing the expected branch. Never reset a working file.
        _ = try OverleafGit.run(["read-tree", "--reset", "HEAD"], at: root)
        try rememberVerifiedBase(prepared)
    }
    static func containsPublication(_ prepared: Prepared, at remote: String) throws -> Bool {
        if prepared.head == remote { return true }
        let review = prepared.review
        if try OverleafGit.run(["merge-base", "--is-ancestor", prepared.head, remote], at: review.stage, allowFailure: true).status == 0 { return true }
        guard prepared.head != review.remoteHead, remote != review.remoteHead else { return false }

        // Overleaf can recreate the commit. Require the exact tree and parent
        // at the start of the remote's first-parent history after preparation.
        let publication = try OverleafGit.run(["show", "-s", "--format=%P %T", prepared.head], at: review.stage).text
            .trimmingCharacters(in: .newlines)
        let fields = publication.split(separator: " ")
        guard fields.count == 2, fields[0] == review.remoteHead else { return false }
        let range = review.remoteHead + ".." + remote
        let history = try OverleafGit.run(["log", "--first-parent", "--ancestry-path", "--format=%P %T", range], at: review.stage).text
        return history.split(separator: "\n").last == publication[...]
    }
    private static func confirmPublication(_ prepared: Prepared, allowPush: Bool = true,
                                           rejecting: OverleafReviewSnapshot.Change? = nil,
                                           recovered: ((OverleafDraft.Recovery) -> Void)? = nil,
                                           record: OverleafGit.RecordTransfer?) throws -> String {
        try Task.checkCancellation()
        let review = prepared.review
        guard try OverleafGit.head(review.root) == prepared.originalHead else {
            throw ReviewRequired("The local Git history changed. Check changes before syncing.")
        }
        // A fresh download already verified this head and fetched it into the local repository.
        if !prepared.resumed, prepared.head == review.remoteHead { return review.remoteHead }
        let local = review.transport.hasPrefix("/") ? ["-c", "protocol.file.allow=always"] : []
        func fetch(_ phase: OverleafGit.Transfer.Phase = .confirm) throws -> String {
            try OverleafGit.transfer(phase, local + ["fetch", "--no-tags", review.transport, "refs/heads/" + review.connection.branch], at: review.stage, credential: review.connection.profileID, record: record)
            return try OverleafGit.run(["rev-parse", "FETCH_HEAD"], at: review.stage).text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var observed: String?
        var attemptedPush = false
        if prepared.resumed {
            let remote = try fetch()
            if try containsPublication(prepared, at: remote) { observed = remote }
            else if prepared.originalHead == prepared.head {
                throw ReviewRequired("Overleaf history no longer contains the installed sync. Review changes. Your local work and recovery copy are kept.")
            } else if remote != review.remoteHead {
                if try canReprepare(from: review.remoteHead, to: remote, at: review.stage) { throw RemoteAdvanced(head: remote) }
                throw ReviewRequired("Overleaf history changed while sync was interrupted. Review changes. Your local work and recovery copy are kept.")
            }
        }
        if observed == nil, prepared.head != review.remoteHead {
            guard allowPush else { throw ReviewRequired("Review local changes from this cached copy before sending them to Overleaf.") }
            if prepared.resumed, try OverleafGit.restoresOlderTree(prepared.localHead, than: review.remoteHead, at: review.stage),
               try !isExactRejection(rejecting, localHead: prepared.head, originalHead: prepared.originalHead, review: review) {
                throw OlderSnapshot()
            }
            if !prepared.resumed {
                let remote = try fetch(.verify)
                if remote != review.remoteHead {
                    if try canReprepare(from: review.remoteHead, to: remote, at: review.stage) { throw RemoteAdvanced(head: remote) }
                    throw ReviewRequired("Overleaf history changed before publishing. Review changes. Your local work is kept.")
                }
            }
            guard try OverleafGit.fingerprint(review.root) == review.fingerprint else { throw OverleafGit.SnapshotChanged() }
            attemptedPush = true
            do {
                try OverleafGit.transfer(.push, local + ["push", review.transport, prepared.head + ":refs/heads/" + review.connection.branch], at: review.stage, credential: review.connection.profileID, record: record)
            } catch {
                try Task.checkCancellation()
                if (error as? OverleafGit.Failure)?.retryAfter != nil { throw error }
                // A failed response may hide either a concurrent push or an already accepted upload.
                let remote = try fetch()
                if try containsPublication(prepared, at: remote) { observed = remote }
                else if remote != review.remoteHead,
                        try canReprepare(from: review.remoteHead, to: remote, at: review.stage) { throw RemoteAdvanced(head: remote) }
                else { throw error }
            }
        }
        // Fetch, rather than ls-remote: Overleaf materialises browser edits when fetching.
        let remote = try observed ?? fetch()
        guard try observed != nil || containsPublication(prepared, at: remote) else {
            throw OverleafGit.Failure("The upload could not be confirmed. Your local work is safe. Retry sync.")
        }
        _ = try OverleafGit.run(["-c", "protocol.file.allow=always", "fetch", review.stage.path, remote], at: review.root)
        if attemptedPush {
            try keepOverwrittenPublication(prepared.head, incoming: remote, in: review, recovered: recovered)
            // The bridge may recreate the commit with a different object ID.
            if try OverleafGit.run(["cat-file", "-e", prepared.head], at: review.root, allowFailure: true).status != 0 {
                _ = try OverleafGit.run(["-c", "protocol.file.allow=always", "fetch", "--no-tags", review.stage.path, prepared.head], at: review.root)
            }
            _ = try OverleafGit.run(["update-ref", recentPublication, prepared.head], at: review.root)
        }
        return remote
    }

    /// A browser can finish an edit after Git accepted our push and replace part of the published text.
    private static func keepOverwrittenPublication(_ published: String, incoming: String, in review: OverleafGit.Review,
                                                   recovered: ((OverleafDraft.Recovery) -> Void)?) throws {
        guard published != incoming else { return }
        let parent = published + "^"
        let changed = try OverleafGit.run(["diff", "--name-only", "-z", published, incoming, "--"], at: review.stage).text
        let sent = try OverleafGit.run(["diff", "--name-only", "-z", parent, published, "--"], at: review.stage).text
        let incomingPaths = Set(changed.split(separator: "\0"))
        for candidate in sent.split(separator: "\0") where incomingPaths.contains(candidate) {
            try Task.checkCancellation()
            let path = String(candidate)
            guard OverleafSourceFiles.validPath(path), OverleafSourceFiles.source(path),
                  let previous = try source(published + ":" + path, at: review.stage) else { continue }
            let before = try source(parent + ":" + path, at: review.stage) ?? ""
            let after = try source(incoming + ":" + path, at: review.stage)
            // Compare against the inverse, including when the browser restores exactly the old text.
            if let after, try !OverleafSourceText.hasOverlappingEdits(base: previous, first: before, second: after) { continue }
            let draft = try OverleafDraft.keepRecoveryCopy(path: path, text: previous, root: review.root)
            recovered?(draft)
        }
    }
    /// Rebase typing that happened during transport onto the prepared result.
    static func reconcile(base: [String: Data], current: [String: Data], result: [String: Data],
                          recoverDraft: ((String, String) throws -> Void)? = nil) throws -> [String: Data] {
        var base = base, current = current, result = result
        let localRenames = exactSourceRenames(base: base, changed: current)
        let remoteRenames = exactSourceRenames(base: base, changed: result)
        for path in Set(localRenames.keys).union(remoteRenames.keys) {
            guard let target = localRenames[path] ?? remoteRenames[path],
                  localRenames[path] == nil || remoteRenames[path] == nil || localRenames[path] == remoteRenames[path] else {
                throw ReviewRequired("A file was moved to different places. Your edits and the recovery copy are kept.", retryAfterEditing: true)
            }
            // Only an unchanged, unique source move supplies identity. Never
            // guess between copies, competing destinations or a deletion.
            for snapshot in [current, result] {
                guard (snapshot[path] != nil) != (snapshot[target] != nil) else {
                    throw ReviewRequired("“\(path)” was moved while its other version changed. Your work is kept.", retryAfterEditing: true)
                }
            }
            base[target] = base.removeValue(forKey: path)
            if let bytes = current.removeValue(forKey: path) { current[target] = bytes }
            if let bytes = result.removeValue(forKey: path) { result[target] = bytes }
        }
        var merged = current
        for path in Set(base.keys).union(result.keys) where base[path] != result[path] {
            if current[path] == base[path] || current[path] == result[path] { merged[path] = result[path]; continue }
            guard let b = base[path].flatMap({ String(data: $0, encoding: .utf8) }),
                  let l = current[path].flatMap({ String(data: $0, encoding: .utf8) }),
                  let r = result[path].flatMap({ String(data: $0, encoding: .utf8) }) else {
                throw ReviewRequired("“\(path)” changed during sync. Your edits and the recovery copy are kept.", retryAfterEditing: true)
            }
            if let recoverDraft, OverleafSourceFiles.source(path) {
                let text = try OverleafSourceText.mergePreferringRemote(base: b, local: l, remote: r)
                if text.recovered, !text.text.utf8.elementsEqual(l.utf8) { try recoverDraft(path, l) }
                merged[path] = Data(text.text.utf8)
            } else {
                merged[path] = Data(try OverleafSourceText.merge(base: b, local: l, remote: r).utf8)
            }
        }
        return merged
    }
    static func exactSourceRenames(base: [String: Data], changed: [String: Data]) -> [String: String] {
        var removed: [Data: [String]] = [:], added: [Data: [String]] = [:]
        for (path, bytes) in base where changed[path] == nil && OverleafSourceFiles.source(path) && bytes.count <= OverleafSource.textLimit && !bytes.isEmpty {
            removed[bytes, default: []].append(path)
        }
        guard !removed.isEmpty else { return [:] }
        for (path, bytes) in changed where base[path] == nil && OverleafSourceFiles.source(path) && bytes.count <= OverleafSource.textLimit && removed[bytes] != nil {
            added[bytes, default: []].append(path)
        }
        var renames: [String: String] = [:]
        for (bytes, paths) in removed where paths.count == 1 {
            if let targets = added[bytes], targets.count == 1 { renames[paths[0]] = targets[0] }
        }
        return renames
    }
    private static func isExactRejection(_ change: OverleafReviewSnapshot.Change?, localHead: String,
                                         originalHead: String, review: OverleafGit.Review) throws -> Bool {
        guard let change, change.singleRange, change.anchor.localPathKnown,
              originalHead == review.remoteHead else { return false }
        let path = change.anchor.file
        let diff = try OverleafGit.run(["diff", "--raw", "--no-renames", "-z", review.remoteHead, localHead, "--"], at: review.stage)
        let entries = diff.text.split(separator: "\0")
        guard entries.count == 2, entries[1] == path else { return false }
        let fields = entries[0].dropFirst().split(separator: " ")
        guard fields.count == 5, fields[0] == fields[1], fields[4] == "M",
              let remote = try source(review.remoteHead + ":" + path, at: review.stage),
              remote.utf8.elementsEqual(change.anchor.source.utf8),
              let local = try source(localHead + ":" + path, at: review.stage) else { return false }
        // The inverse of one verified suggestion may recreate an older tree.
        return try local.utf8.elementsEqual(change.rejectedSource().utf8)
    }

    private static func source(_ ref: String, at root: URL) throws -> String? {
        let result = try OverleafGit.run(["show", ref], at: root, allowFailure: true)
        guard result.status == 0, result.data.count <= OverleafSource.textLimit else { return nil }
        return String(data: result.data, encoding: .utf8)
    }
}

import Foundation
import CryptoKit
import Security
import LocalAuthentication

struct OverleafConnection: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var profileID = UUID()
    let projectID: String
    var name: String
    var account: String
    var branch: String
    var webURL: URL { URL(string: "https://www.overleaf.com/project/" + projectID)! }
    var remote: String { "https://git@git.overleaf.com/" + projectID }
    static func projectID(_ value: String) -> String? {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https", ["www.overleaf.com", "overleaf.com", "git.overleaf.com"].contains(url.host), url.password == nil, url.query == nil, url.fragment == nil, url.port == nil else { return nil }
        let parts = url.path.split(separator: "/")
        let id = url.host == "git.overleaf.com" && parts.count == 1 ? String(parts[0]) : parts.count == 2 && parts[0] == "project" ? String(parts[1]) : ""
        return id.range(of: "^[a-fA-F0-9]{24}$", options: .regularExpression) != nil ? id.lowercased() : nil
    }
}

enum OverleafCredential {
    static let service = "local.remile.overleaf.git"
    private static let lock = NSLock()
    private static var tokens: [UUID: String] = [:]
    enum Availability { case available, missing, locked }
    static func availability(_ id: UUID) -> Availability {
        lock.lock(); let cached = tokens[id] != nil; lock.unlock()
        if cached { return .available }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        let result = KeychainAccess.read(matching: query, interactive: false)
        if result.status == errSecItemNotFound { return .missing }
        return result.status == errSecSuccess && result.data != nil ? .available : .locked
    }
    static func read(_ id: UUID, interactive: Bool = false) throws -> String {
        lock.lock()
        if let token = tokens[id] { lock.unlock(); return token }
        lock.unlock()
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        let result = KeychainAccess.read(matching: query, interactive: interactive)
        switch result.status {
        case errSecItemNotFound:
            throw OverleafGit.Failure("No Git token is saved for this account. Open Git token in Connection options.")
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            throw OverleafGit.Failure("Retry from the Overleaf sync menu to allow Keychain access to the saved Git token.")
        default:
            guard result.status == errSecSuccess, let data = result.data,
                  let token = String(data: data, encoding: .utf8), !token.isEmpty else {
                throw OverleafGit.Failure("Could not read the saved Git token from Keychain.")
            }
            lock.lock(); tokens[id] = token; lock.unlock(); return token
        }
    }
    static func store(_ token: String, id: UUID) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString]
        let attributes: [String: Any] = [kSecValueData as String: Data(token.utf8), kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemAdd(query.merging(attributes, uniquingKeysWith: { _, new in new }) as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw OverleafGit.Failure("Unable to save the credential in Keychain.") }
        if status == errSecDuplicateItem, SecItemUpdate(query as CFDictionary, attributes as CFDictionary) != errSecSuccess { throw OverleafGit.Failure("Unable to update the Keychain credential.") }
        lock.lock(); tokens[id] = token; lock.unlock()
    }
    static func erase(_ id: UUID) throws {
        let status = SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw OverleafGit.Failure("The saved Git token could not be removed. Unlock Keychain and try again.") }
        lock.lock(); tokens.removeValue(forKey: id); lock.unlock()
    }
    static func remove(_ id: UUID) { try? erase(id) }

}

enum OverleafGit {
    struct SnapshotChanged: Error {}

    static func head(_ root: URL) throws -> String {
        try run(["rev-parse", "HEAD"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    struct Failure: LocalizedError {
        let errorDescription: String?
        let retryAfter: TimeInterval?
        let httpStatus: Int?
        init(_ message: String, retryAfter: TimeInterval? = nil, httpStatus: Int? = nil) {
            errorDescription = message; self.retryAfter = retryAfter; self.httpStatus = httpStatus
        }
    }
    struct Transfer: Sendable {
        enum Phase: String { case fetch, verify, push, confirm }
        let phase: Phase
        let milliseconds: Int
        let succeeded: Bool
        let httpStatus: Int?

        var status: [String: Any] {
            var value: [String: Any] = ["phase": phase.rawValue, "milliseconds": milliseconds, "succeeded": succeeded]
            if let httpStatus { value["httpStatus"] = httpStatus }
            return value
        }
    }
    typealias RecordTransfer = (Transfer) -> Void
    struct Result { let status: Int32; let data: Data; var text: String { String(decoding: data, as: UTF8.self) } }
    struct Change: Identifiable, Sendable {
        let path: String
        let local: String
        let remote: String
        let result: String
        let conflict: Bool
        var versionsDiffer = true
        var localExists = true
        var remoteExists = true
        var conflictPlan: OverleafConflictPlan?
        var id: String { path }
    }
    enum ReviewVersion: Sendable { case local, overleaf }
    typealias HunkChoices = [String: [Int: ReviewVersion]]
    static func sameTree(_ first: String, _ second: String, at root: URL) throws -> Bool {
        let trees = try run(["show", "-s", "--format=%T", first, second], at: root).text.split(separator: "\n")
        return trees.count == 2 && trees[0] == trees[1]
    }

    static func restoresOlderTree(_ commit: String, than remote: String, at root: URL) throws -> Bool {
        let trees = try run(["show", "-s", "--format=%T", commit, remote], at: root).text.split(separator: "\n")
        guard trees.count == 2, trees[0] != trees[1] else { return false }
        let history = try run(["log", "--format=%T", remote], at: root).text
        return history.split(separator: "\n").contains(trees[0])
    }
    struct Review: Sendable {
        let id = UUID()
        let connection: OverleafConnection
        let root: URL
        let stage: URL
        let fingerprint: String
        let remoteHead: String
        let transport: String
        let changes: [Change]
        let localChanges: Bool
        var localFiles: [String: Data] = [:]
        var localHead: String?
    }
    /// Git output is bounded on disk, so large repositories cannot block a full pipe.
    static func run(_ args: [String], at directory: URL, credential: UUID? = nil, allowFailure: Bool = false, input: Data? = nil, index: URL? = nil) throws -> Result {
        try Task.checkCancellation()
        let networking = args.contains { $0.hasPrefix("https://") || $0.hasPrefix("http://") || $0.hasPrefix("ssh://") }
        if networking { try NetworkAccess.requireOnline() }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("remile-git-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let output = scratch.appendingPathComponent("output"), errors = scratch.appendingPathComponent("errors")
        FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600]); FileManager.default.createFile(atPath: errors.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let stdout = try FileHandle(forWritingTo: output), stderr = try FileHandle(forWritingTo: errors)
        defer { try? stdout.close(); try? stderr.close() }
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/git"); process.currentDirectoryURL = directory
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        process.arguments = ["-c", "credential.helper=", "-c", "core.hooksPath=/dev/null", "-c", "protocol.file.allow=never", "-c", "core.quotePath=false", "-c", "core.fileMode=false", "-c", "http.sslVerify=true", "-c", "http.followRedirects=false"] + args
        var environment = ProcessInfo.processInfo.environment
        for key in environment.keys where key.hasPrefix("GIT_") { environment.removeValue(forKey: key) }
        environment.removeValue(forKey: "REMILE_GIT_TOKEN")
        environment["GIT_TERMINAL_PROMPT"] = "0"; environment["LC_ALL"] = "C"; environment["GIT_CONFIG_NOSYSTEM"] = "1"; environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        if let index { environment["GIT_INDEX_FILE"] = index.path }
        environment["GIT_AUTHOR_NAME"] = "remile."; environment["GIT_AUTHOR_EMAIL"] = "local@remile.invalid"
        environment["GIT_COMMITTER_NAME"] = "remile."; environment["GIT_COMMITTER_EMAIL"] = "local@remile.invalid"
        if let credential, args.contains(where: { $0.hasPrefix("https://git@git.overleaf.com/") }) {
            let askpass = scratch.appendingPathComponent("askpass")
            let script = "#!/bin/sh\ncase \"$1\" in *Username*) printf '%s\\n' git ;; *) printf '%s\\n' \"$REMILE_GIT_TOKEN\" ;; esac\n"
            try script.write(to: askpass, atomically: true, encoding: .utf8); try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: askpass.path)
            environment["GIT_ASKPASS"] = askpass.path
            // Only the child process receives the secret. No token in arguments, scripts or Git configuration.
            environment["REMILE_GIT_TOKEN"] = try OverleafCredential.read(credential)
        }
        process.environment = environment; process.standardOutput = stdout; process.standardError = stderr
        if let input { let path = scratch.appendingPathComponent("input"); try input.write(to: path); process.standardInput = try FileHandle(forReadingFrom: path) }
        else { process.standardInput = FileHandle.nullDevice }
        var lease: UUID?
        if networking { lease = try NetworkAccess.gate.start(process) } else { try process.run() }
        defer { if let lease { NetworkAccess.gate.release(lease) } }
        let deadline = DispatchTime.now() + .seconds(90)
        while finished.wait(timeout: .now() + .milliseconds(250)) == .timedOut {
            if (Task.isCancelled || DispatchTime.now() >= deadline), process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        let size = (try output.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
        guard size < 32 * 1024 * 1024 else { throw Failure("The project diff is too large to review at once.") }
        let result = Result(status: process.terminationStatus, data: try Data(contentsOf: output))
        // Never return server output: redirects, credentials and private remotes can appear in Git errors.
        if result.status != 0 && !allowFailure {
            if networking, let error = try? FileHandle(forReadingFrom: errors) {
                defer { try? error.close() }
                let message = String(decoding: (try? error.read(upToCount: 65536)) ?? Data(), as: UTF8.self).lowercased()
                throw transportFailure(message)
            }
            throw Failure("Could not complete the Git operation. Check the connection, project access and Git token, then retry.")
        }
        return result
    }
    static func transportFailure(_ message: String) -> Failure {
        let status = message.range(of: "returned error: ").flatMap { Int(message[$0.upperBound...].prefix(3)) }
            .flatMap { (400...599).contains($0) ? $0 : nil }
        if status == 429 || message.contains("error: 429") || message.contains("too many requests") || message.contains("rate limit") {
            return Failure("Overleaf is receiving too many requests. Your work is saved locally. Sync will retry later.", retryAfter: 300, httpStatus: status)
        }
        if status == 403 { return Failure("Overleaf refused the Git request (HTTP 403). Sync will try again.", retryAfter: 120, httpStatus: status) }
        return Failure("Could not complete the Git operation. Check the connection, project access and Git token, then retry.", httpStatus: status)
    }
    static func transfer(_ phase: Transfer.Phase, _ args: [String], at root: URL, credential: UUID, record: RecordTransfer?) throws {
        let start = DispatchTime.now().uptimeNanoseconds
        func emit(_ succeeded: Bool, _ status: Int?) {
            record?(.init(phase: phase, milliseconds: Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000),
                          succeeded: succeeded, httpStatus: status))
        }
        do {
            _ = try run(args, at: root, credential: credential)
            emit(true, nil)
        } catch {
            emit(false, (error as? Failure)?.httpStatus)
            throw error
        }
    }
    static func clone(_ connection: OverleafConnection, root: URL, transport: String? = nil) throws -> String {
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        let options = transport == nil ? [] : ["-c", "protocol.file.allow=always"]
        _ = try run(options + ["clone", "--single-branch", "--", transport ?? connection.remote, root.path], at: root.deletingLastPathComponent(), credential: connection.profileID)
        _ = try run(["config", "core.autocrlf", "false"], at: root)
        try excludePrivateFiles(root)
        return try run(["symbolic-ref", "--short", "HEAD"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func hasCheckout(_ root: URL) -> Bool {
        let metadata = root.appendingPathComponent(".git")
        let head = metadata.appendingPathComponent("HEAD")
        let directory = try? metadata.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let file = try? head.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return directory?.isDirectory == true && directory?.isSymbolicLink != true
            && file?.isRegularFile == true && file?.isSymbolicLink != true
    }

    static func verifyLocalSource(root: URL, clone: URL) throws {
        let remote = try OverleafSourceFiles.scan(clone)
        let indexed = try run(["ls-files", "-z"], at: clone).text.split(separator: "\0").map(String.init)
        guard Set(indexed) == Set(remote.keys), try OverleafSourceFiles.scan(root) == remote else {
            throw Failure("Your local files and Overleaf differ. Review them in Overleaf before connecting Git.")
        }
    }

    /// Keep the working copy and its recovered drafts at their original URLs.
    static func installGitMetadata(root: URL, clone: URL, remote: String, persist: () throws -> Void) throws {
        let manager = FileManager.default
        let current = root.appendingPathComponent(".git")
        let incoming = clone.appendingPathComponent(".git")
        let existing = manager.fileExists(atPath: current.path)
        if existing {
            let attributes = try current.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { throw OverleafSourceFiles.Failure.invalid }
            if manager.fileExists(atPath: current.appendingPathComponent("HEAD").path) {
                // Resume after an interruption between installing metadata and recording the connection.
                let configuredRemote = try run(["config", "--local", "--get", "remote.origin.url"], at: root).text
                guard configuredRemote.trimmingCharacters(in: .newlines) == remote, try head(root) == head(clone) else {
                    throw Failure("This folder already has Git history. Your files are saved here.")
                }
                try persist()
                return
            }
            let privateEntries = try manager.contentsOfDirectory(at: current, includingPropertiesForKeys: nil)
            guard privateEntries.allSatisfy({ ["remile-drafts", "remile-draft-recovery"].contains($0.lastPathComponent) }) else {
                throw Failure("This folder already has Git metadata. Your files are saved here.")
            }
            guard try !OverleafDraft.hasEntries(root) else { throw Failure("Finish saving local drafts before connecting Git.") }
            for entry in privateEntries {
                try manager.copyItem(at: entry, to: incoming.appendingPathComponent(entry.lastPathComponent))
            }
        }
        let flags = UInt32(existing ? RENAME_SWAP : RENAME_EXCL)
        guard renameatx_np(AT_FDCWD, incoming.path, AT_FDCWD, current.path, flags) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        do { try persist() }
        catch {
            // Restore the previous metadata so the same copy can be connected again.
            _ = renameatx_np(AT_FDCWD, current.path, AT_FDCWD, incoming.path, flags)
            throw error
        }
    }
    static func checkLocalCopyForRemoval(_ project: OverleafConnection, root: URL, recovery: URL) throws {
        let manager = FileManager.default
        let receipt = recovery.appendingPathComponent(project.id.uuidString.lowercased() + ".json")
        if try OverleafDraft.recoveredCopies(root) != nil {
            throw Failure("Move the recovered drafts to another folder before freeing space.")
        }
        guard try !OverleafDraft.hasEntries(root),
              !manager.fileExists(atPath: receipt.path),
              !manager.fileExists(atPath: OverleafSyncRecovery.stage(project, recovery: recovery).path),
              try run(["for-each-ref", "--format=%(refname)", OverleafSyncRecovery.pendingReference], at: root).data.isEmpty else {
            throw Failure("Finish the pending sync before freeing space.")
        }
        let extraFiles = try run(["ls-files", "--others", "-z"], at: root).text.split(separator: "\0")
        let indexed = try run(["ls-files", "-v", "-z"], at: root).text.split(separator: "\0")
        guard extraFiles.allSatisfy({ $0.split(separator: "/").last == ".DS_Store" }),
              indexed.allSatisfy({ $0.hasPrefix("H ") }),
              try run(["status", "--porcelain", "--untracked-files=no", "--ignore-submodules=none"], at: root).data.isEmpty else {
            throw Failure("Local changes or extra files are still here. Sync or move them before freeing space.")
        }
        let references = try run(["for-each-ref", "--format=%(refname)"], at: root).text.split(separator: "\n")
            .map(String.init).filter { !OverleafSyncRecovery.isManagedReference($0) }
        let input = Data((references.joined(separator: "\n") + "\n").utf8)
        guard try run(["rev-list", "--max-count=1", "--stdin", "^HEAD"], at: root, input: input).data.isEmpty else {
            throw Failure("This copy contains other local Git history. Keep it or back up that history before freeing space.")
        }
    }

    static func verifyRemovableCopy(_ project: OverleafConnection, root: URL, recovery: URL, transport: String? = nil) throws {
        try checkLocalCopyForRemoval(project, root: root, recovery: recovery)
        let initialHead = try head(root)
        let branch = "refs/heads/" + project.branch
        let options = transport == nil ? [] : ["-c", "protocol.file.allow=always"]
        let remote = try run(options + ["ls-remote", "--exit-code", "--refs", "--", transport ?? project.remote, branch],
                             at: root, credential: project.profileID).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard remote == initialHead + "\t" + branch else {
            throw Failure("Sync with Overleaf before freeing space.")
        }
        try checkLocalCopyForRemoval(project, root: root, recovery: recovery)
        guard try head(root) == initialHead else { throw Failure("The project changed. Sync and try again.") }
    }

    private static func excludePrivateFiles(_ root: URL) throws {
        let path = root.appendingPathComponent(".git/info/exclude")
        let original = (try? String(contentsOf: path, encoding: .utf8)) ?? ""
        guard !original.contains("# remile. local data") else { return }
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (original + "\n# remile. local data\n.DS_Store\nThumbs.db\n.remile/\n.env\n.env.*\n*.pem\n*.key\n.git-credentials\n.ssh/\n").write(to: path, atomically: true, encoding: .utf8)
    }
    static func fingerprint(_ root: URL) throws -> String {
        let names = try run(["ls-files", "-z", "--cached", "--others", "--exclude-standard"], at: root).text.split(separator: "\0").map(String.init)
        var hash = SHA256()
        for path in Set(names).sorted() {
            let url = try TeXFileSystem.url(path, root: root)
            hash.update(data: Data(path.utf8)); hash.update(data: Data([0]))
            if FileManager.default.fileExists(atPath: url.path) {
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true, (values.fileSize ?? 0) <= 128 * 1024 * 1024 else { throw Failure("Review ordinary project files up to 128 MB each.") }
                hash.update(data: try Data(contentsOf: url, options: .mappedIfSafe))
            } else { hash.update(data: Data("missing".utf8)) }
        }
        hash.update(data: try run(["rev-parse", "HEAD"], at: root).data)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func prepare(_ connection: OverleafConnection, root: URL, reviewRoot: URL, transport: String? = nil,
                        includeContents: Bool = true, stageDirectory: URL? = nil, fetchedRemote: String? = nil,
                        record: RecordTransfer? = nil) throws -> Review {
        try excludePrivateFiles(root)
        let transport = transport ?? connection.remote
        let remote: String
        if let fetchedRemote {
            remote = fetchedRemote
        } else {
            try transfer(.fetch, (transport.hasPrefix("/") ? ["-c", "protocol.file.allow=always"] : []) + ["fetch", "--no-tags", transport, "refs/heads/" + connection.branch], at: root, credential: connection.profileID, record: record)
            remote = try run(["rev-parse", "FETCH_HEAD"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let stage = stageDirectory ?? reviewRoot.appendingPathComponent(UUID().uuidString)
        let originalHead = try head(root)
        if originalHead == remote,
           try run(["status", "--porcelain", "--untracked-files=normal"], at: root).data.isEmpty {
            return Review(connection: connection, root: root, stage: stage, fingerprint: "", remoteHead: remote, transport: transport, changes: [], localChanges: false)
        }
        let before = try fingerprint(root)
        if stageDirectory != nil { try OverleafSyncRecovery.checkCapacity(root: root, recovery: reviewRoot) }
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A private review copy keeps merges and conflicts away from the active editor.
        _ = try run(["-c", "protocol.file.allow=always", "clone", "--shared", "--no-checkout", "--", root.path, stage.path], at: reviewRoot)
        do {
            _ = try run(["checkout", "-b", "remile-review", "HEAD"], at: stage)
            let patch = try run(["diff", "--binary", "HEAD", "--"], at: root).data
            if !patch.isEmpty { _ = try run(["apply", "--binary", "--index", "-"], at: stage, input: patch) }
            let untracked = try run(["ls-files", "--others", "--exclude-standard", "-z"], at: root).text.split(separator: "\0").map(String.init)
            for path in untracked {
                let from = try TeXFileSystem.url(path, root: root), to = try TeXFileSystem.url(path, root: stage)
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: from, to: to)
            }
            // Automatic sync reconciles later edits against this private copy.
            if !includeContents, try fingerprint(root) != before { throw SnapshotChanged() }
            _ = try run(["add", "-A"], at: stage)
            let dirty = try run(["diff", "--cached", "--quiet"], at: stage, allowFailure: true).status != 0
            if dirty { _ = try run(["-c", "commit.gpgsign=false", "commit", "-m", "Local writing changes"], at: stage) }
            let localHead = try head(stage)
            if try sameTree(localHead, remote, at: stage) {
                guard try fingerprint(root) == before else { throw SnapshotChanged() }
                return Review(connection: connection, root: root, stage: stage, fingerprint: before, remoteHead: remote,
                              transport: transport, changes: [], localChanges: false)
            }
            let localFiles = try OverleafSourceFiles.scan(stage)
            let conflicts: Set<String>
            let base: String
            let ancestor = try run(["merge-base", localHead, remote], at: stage, allowFailure: true)
            let commonHead = ancestor.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if originalHead != remote, commonHead != originalHead, try sameTree(originalHead, remote, at: stage) {
                // A rewritten history with identical source is already a shared base.
                base = originalHead
                conflicts = []
            } else {
                guard ancestor.status == 0 else {
                    throw OverleafGitSync.ReviewRequired("Overleaf history no longer shares a base with this copy. Your work is kept.")
                }
                base = commonHead
                let merge = try run(["-c", "commit.gpgsign=false", "merge", "--no-commit", remote], at: stage, allowFailure: true)
                conflicts = Set(try run(["diff", "--name-only", "--diff-filter=U", "-z"], at: stage).text.split(separator: "\0").map(String.init))
                guard merge.status == 0 || !conflicts.isEmpty else { throw Failure("These revisions could not be merged. The local project is unchanged.") }
            }
            let localNames = try run(["diff", "--name-only", "-z", base, localHead, "--"], at: stage).text.split(separator: "\0").map(String.init)
            let remoteNames = try run(["diff", "--name-only", "-z", base, remote, "--"], at: stage).text.split(separator: "\0").map(String.init)
            let differentVersions = includeContents
                ? Set(try run(["diff", "--no-renames", "--name-only", "-z", localHead, remote, "--"], at: stage).text.split(separator: "\0").map(String.init))
                : []
            func content(_ ref: String, _ path: String) throws -> (text: String, exists: Bool) {
                let result = try run(["show", ref + ":" + path], at: stage, allowFailure: true)
                guard result.status == 0 else { return ("", false) }
                let data = result.data
                let text = data.count < 600_000 && !data.contains(0) ? String(data: data, encoding: .utf8) ?? "Binary file" : "Binary file"
                return (text, true)
            }
            let paths = includeContents ? differentVersions.union(conflicts) : Set(localNames + remoteNames)
            let changes = try paths.sorted().map { path in
                // Automatic sync needs paths and conflict flags, not three display copies per file.
                if !includeContents { return Change(path: path, local: "", remote: "", result: "", conflict: conflicts.contains(path)) }
                let url = try TeXFileSystem.url(path, root: stage)
                let data = (try? Data(contentsOf: url)) ?? Data()
                let text = data.count < 600_000 && !data.contains(0) ? String(data: data, encoding: .utf8) ?? "Binary file" : "Binary file"
                let local = try content(localHead, path), incoming = try content(remote, path)
                var change = Change(path: path, local: local.text, remote: incoming.text, result: text,
                              conflict: conflicts.contains(path), versionsDiffer: differentVersions.contains(path),
                              localExists: local.exists, remoteExists: incoming.exists)
                if change.conflict, local.exists, incoming.exists, OverleafSourceFiles.source(path) {
                    change.conflictPlan = OverleafConflictPlan(merged: text, local: local.text, remote: incoming.text, head: remote)
                }
                return change
            }
            if includeContents, try fingerprint(root) != before {
                throw Failure("The local files changed while checking. Check again to review the latest version.")
            }
            return Review(connection: connection, root: root, stage: stage, fingerprint: before, remoteHead: remote,
                          transport: transport, changes: changes, localChanges: dirty || !localNames.isEmpty,
                          localFiles: localFiles, localHead: localHead)
        } catch { try? FileManager.default.removeItem(at: stage); throw error }
    }
    static func applyVersion(_ version: ReviewVersion, path: String, in review: Review) throws {
        guard let local = review.localHead, review.changes.contains(where: { $0.path == path && $0.versionsDiffer }) else {
            throw Failure("Open a new comparison to choose a file version.")
        }
        let remote = review.remoteHead
        let branch = "refs/heads/" + review.connection.branch
        let fileTransport = review.transport.hasPrefix("/") ? ["-c", "protocol.file.allow=always"] : []
        let credential = review.connection.profileID
        _ = try run(fileTransport + ["fetch", "--no-tags", review.transport, branch], at: review.root, credential: credential)
        let branchHead = try run(["rev-parse", "FETCH_HEAD"], at: review.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard branchHead == remote, try fingerprint(review.root) == review.fingerprint else {
            throw Failure("The project changed. Check again to review the latest versions.")
        }

        let pathspec = ":(literal)" + path
        let from = version == .local ? remote : local
        let to = version == .local ? local : remote
        let patch = try run(["diff", "--binary", "--no-renames", "--no-textconv", from, to, "--", pathspec], at: review.stage).data
        guard !patch.isEmpty else { return }
        if version == .overleaf {
            // Keep the reviewed local snapshot in the existing bounded Git recovery history.
            let recovery = OverleafSyncRecovery.reference()
            _ = try run(["apply", "--check", "-"], at: review.root, input: patch)
            _ = try run(["-c", "protocol.file.allow=always", "fetch", "--no-tags", "--no-write-fetch-head",
                         review.stage.path, local + ":" + recovery], at: review.root)
            guard try fingerprint(review.root) == review.fingerprint else { throw SnapshotChanged() }
            _ = try run(["apply", "-"], at: review.root, input: patch)
            try? OverleafSyncRecovery.trimReferences(at: review.root)
        } else {
            // Seed a separate index from Overleaf so other reviewed files stay out of this publication.
            let index = review.stage.appendingPathComponent(".git/remile-version-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: index) }
            _ = try run(["read-tree", remote], at: review.stage, index: index)
            _ = try run(["apply", "--cached", "-"], at: review.stage, input: patch, index: index)
            let tree = try run(["write-tree"], at: review.stage, index: index).text.trimmingCharacters(in: .whitespacesAndNewlines)
            let commit = try run(["commit-tree", tree, "-p", remote, "-m", "Publish reviewed file"], at: review.stage)
                .text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard try fingerprint(review.root) == review.fingerprint else { throw SnapshotChanged() }
            _ = try run(fileTransport + ["push", "--force-with-lease=" + branch + ":" + remote, review.transport, commit + ":" + branch],
                        at: review.stage, credential: credential)
        }
    }

    static func finish(_ review: Review, choices: [String: Bool], hunks: HunkChoices = [:], publish: Bool) throws {
        guard try fingerprint(review.root) == review.fingerprint else { throw Failure("The local files changed. Check again before applying this review.") }
        var resolved = [URL: Data]()
        for change in review.changes where change.conflict {
            if choices[change.path] != nil, hunks[change.path] == nil { continue }
            guard choices[change.path] == nil, let picks = hunks[change.path],
                  let text = change.conflictPlan?.resolved(picks) else { throw Failure("Resolve every conflict before applying changes.") }
            let url = try TeXFileSystem.url(change.path, root: review.stage)
            guard try Data(contentsOf: url) == Data(change.result.utf8) else { throw Failure("The comparison changed. Check again.") }
            resolved[url] = Data(text.utf8)
        }
        for (url, data) in resolved { try data.write(to: url, options: .atomic) }
        for change in review.changes where change.conflict {
            guard let local = choices[change.path] else { continue }
            let side = local ? "--ours" : "--theirs"
            // A deleted side has no stage entry. Selecting it means deleting this file.
            let result = try run(["checkout", side, "--", change.path], at: review.stage, allowFailure: true)
            if result.status != 0 {
                let stage = local ? ":2:" : ":3:"
                guard try run(["cat-file", "-e", stage + change.path], at: review.stage, allowFailure: true).status != 0 else { throw Failure("Could not resolve this file.") }
                let path = try TeXFileSystem.url(change.path, root: review.stage)
                if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
            }
        }
        _ = try run(["add", "-A"], at: review.stage)
        let mergePending = FileManager.default.fileExists(atPath: review.stage.appendingPathComponent(".git/MERGE_HEAD").path)
        if mergePending { _ = try run(["-c", "commit.gpgsign=false", "commit", "-m", "Merge reviewed Overleaf changes"], at: review.stage) }
        let fileTransport = review.transport.hasPrefix("/") ? ["-c", "protocol.file.allow=always"] : []
        _ = try run(fileTransport + ["fetch", "--no-tags", review.transport, "refs/heads/" + review.connection.branch], at: review.root, credential: review.connection.profileID)
        let current = try run(["rev-parse", "FETCH_HEAD"], at: review.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard current == review.remoteHead, try fingerprint(review.root) == review.fingerprint else { throw Failure("The project changed. Check again. Your local edits are safe.") }
        if publish {
            let tree = try run(["write-tree"], at: review.stage).text.trimmingCharacters(in: .whitespacesAndNewlines)
            let commit = try run(["commit-tree", tree, "-p", review.remoteHead, "-m", "Update reviewed manuscript"], at: review.stage).text.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try run(["update-ref", "HEAD", commit], at: review.stage)
            _ = try run(fileTransport + ["push", review.transport, "HEAD:refs/heads/" + review.connection.branch], at: review.stage, credential: review.connection.profileID)
        }
        // Fetch the accepted tree before dropping the private review copy.
        _ = try run(["-c", "protocol.file.allow=always", "fetch", review.stage.path, "HEAD"], at: review.root)
        guard try fingerprint(review.root) == review.fingerprint else { throw Failure("The remote action finished, but local files changed. Reopen the comparison to reconcile them.") }
        _ = try run(["reset", "--hard", "FETCH_HEAD"], at: review.root)
        _ = try run(["gc", "--auto"], at: review.root, allowFailure: true)
    }
}

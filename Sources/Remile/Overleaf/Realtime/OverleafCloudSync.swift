import Foundation

/// One Cloud writer for cached documents and their project files.
@MainActor final class OverleafCloudSync {
    private struct HeldSource {
        enum Anchor {
            case checkpoint(OverleafLive.Checkpoint)
            case disk(String?)
        }
        let anchor: Anchor
        var checkedRevision: Int?
    }

    private weak var project: TeXProject?
    private weak var library: OverleafLibrary?
    private let connection: OverleafConnection
    private let makeChannel: () -> any OverleafLiveChannel
    private let authenticate: (UUID) async throws -> Void
    private let mayStart: () -> Bool
    var presenceVisible = true
    typealias AttachmentWriter = (OverleafConnection, String, String, String, Data?) async throws -> Void
    private let writeAttachment: AttachmentWriter
    private var publishingFiles = false
    private var fileWriteRetryAt = Date.distantPast
    private(set) var fileChangeIssue: String?
    private let loadAttachments: (Set<String>, OverleafConnection) async throws -> [String: Data]
    private let notify: () -> Void
    private let journal: URL
    private var socket: (any OverleafLiveChannel)?
    private var lease: OverleafWriterLease?
    private var reader: Task<Void, Never>?
    private var sender: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempts = 0
    private var connectedAt: Date?
    private var epoch = UUID()
    private var states: [String: OverleafLive.State] = [:]
    private var paths: [String: String] = [:]
    // Keep the merge ancestor separate while the in-memory server snapshot advances.
    private var heldSources: [String: HeldSource] = [:]
    private var tree: OverleafLiveTree?
    private var treeUpdate: UUID?
    private var updatingTree: Bool { treeUpdate != nil }
    private var attachmentTask: Task<Void, Never>?
    private var attachmentTree: OverleafLiveTree?
    private var attachmentIDs = Set<String>()
    private var attachmentRevision = UUID()
    private var fileRevision = 0
    private var remoteFilePaths: Set<String>?
    private var remoteAttachmentDigests: [String: String] = [:]
    private var localAttachments: [String: OverleafLiveAttachmentScan.Measurement] = [:]
    private var attachmentScan = UUID()
    private var activePath: String?
    private var refreshingPath: String?
    private var sawConcurrentUpdate = false
    private var retryAfter = Date.distantPast
    private(set) var connected = false
    private(set) var connecting = false
    private(set) var issue: String?
    private(set) var recoveredDraftsDirectory: URL?
    private(set) var lastConfirmedAt: Date?
    private(set) var localFileChangePaths: [String] = []
    private(set) var hasQueuedFileChanges = false
    var hasLocalFileChanges: Bool { !localFileChangePaths.isEmpty }
    var reconnecting: Bool { reconnectTask != nil }
    var syncingFiles: Bool { updatingTree || attachmentTask != nil || publishingFiles }
    var heldSourcePaths: [String] { heldSources.keys.compactMap { paths[$0] }.sorted() }
    var hasAttachmentsToCheck: Bool { hasQueuedFileChanges || !remoteAttachmentDigests.isEmpty }
    var safeToSwitch: Bool {
        connected && attachmentTree == nil && !publishingFiles && !updatingTree && pending == 0 && project?.dirty == false && project?.fileRevision == fileRevision
    }

    func confirmsSource(_ source: String, document: String, path: String) -> Bool {
        safeToSwitch && refreshingPath != path && paths[document] == path && SourceDigest.same(states[path]?.base.text, source)
    }

    init(project: TeXProject, library: OverleafLibrary, connection: OverleafConnection,
         makeChannel: (() -> any OverleafLiveChannel)? = nil,
         authenticate: @escaping (UUID) async throws -> Void = { try await OverleafWebIdentity.restore($0) },
         mayStart: @escaping () -> Bool = { true },
         loadAttachments: @escaping (Set<String>, OverleafConnection) async throws -> [String: Data] = OverleafLiveDownload.attachments,
         writeAttachment: @escaping AttachmentWriter = {
             try await OverleafReviewWrite.writeAttachment($0, entity: $1, folder: $2, name: $3, bytes: $4)
         },
         notify: @escaping () -> Void) {
        self.project = project; self.library = library; self.connection = connection
        self.makeChannel = makeChannel ?? { OverleafLiveSocket(project: connection.projectID, profile: connection.profileID) }
        self.authenticate = authenticate; self.mayStart = mayStart; self.notify = notify
        self.loadAttachments = loadAttachments; self.writeAttachment = writeAttachment
        journal = library.directory.appendingPathComponent("CloudWebSocket", isDirectory: true)
    }

    var pending: Int {
        guard let project else { return 0 }
        let count = states.reduce(into: 0) { count, entry in
            let (path, state) = entry
            if heldSources[state.key.document] != nil || state.inFlight != nil || !SourceDigest.same(project.buffers[path], state.base.text) { count += 1 }
        }
        return count > 0 ? count : (project.dirty ? 1 : 0)
    }

    func start() async {
        guard mayStart(), !connected, !connecting, let project, let library, !library.busy, library.review == nil else { return }
        guard !library.liveOwned.contains(connection.id), !library.offlineMode, library.hasNetwork, !NetworkAccess.offline else { return }
        guard Date() >= retryAfter else { return }
        reconnectTask?.cancel(); reconnectTask = nil
        let attempt = UUID(); epoch = attempt
        connecting = true; issue = nil; notify()
        do {
            lease = try library.writerLease(connection)
            library.liveOwned.insert(connection.id)
            try await authenticate(connection.profileID)
            try check(attempt)
            let channel = makeChannel()
            socket = channel
            let metadata = try await channel.connect()
            try check(attempt)
            let liveTree = try OverleafLiveTree(project: metadata, expectedID: connection.projectID)
            if tree == nil, FileManager.default.fileExists(atPath: treeURL.path) {
                let url = treeURL
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? Int.max) <= 8_000_000 else {
                    throw OverleafLiveWire.Failure.changedTree
                }
                tree = try JSONDecoder().decode(OverleafLiveTree.self, from: Data(contentsOf: url))
            }
            let documents = try liveTree.files().filter { $0.value.text }.sorted { $0.value.path < $1.value.path }
            guard !documents.isEmpty, documents.count <= 256 else { throw OverleafLiveWire.Failure.changedTree }
            let snapshots = try await snapshots(for: documents.map(\.key), channel: channel)
            try check(attempt)
            try await updateTree(liveTree, channel: channel, attempt: attempt, initial: snapshots)
            states.removeAll(); paths.removeAll(); heldSources.removeAll()
            for (id, document) in documents {
                guard let remote = snapshots[id], let local = project.buffers[document.path] else {
                    throw OverleafLiveWire.Failure.changedTree
                }
                let key = OverleafLive.Key(profile: connection.profileID, project: connection.projectID, document: id)
                let checkpoint = checkpointURL(key)
                let currentDisk = try diskSource(document.path, root: project.root)
                guard SourceDigest.same(currentDisk, local) || SourceDigest.same(currentDisk, project.savedSource(document.path)) else {
                    throw OverleafSource.Failure.staleDraft
                }
                let anchor: HeldSource.Anchor
                if FileManager.default.fileExists(atPath: checkpoint.path) {
                    anchor = .checkpoint(try OverleafLiveJournal.load(from: checkpoint, for: key))
                } else {
                    anchor = .disk((try? OverleafSource.validate(currentDisk)) == nil ? nil : currentDisk)
                }
                do {
                    let merged = try Self.reconcile(anchor: anchor, local: local, remote: remote)
                    let state = try OverleafLive.State(key: key, base: remote, local: merged.text)
                    try install(document.path, local: local, expectedDisk: currentDisk, state: state, recoverLocal: merged.recovered)
                } catch OverleafSource.Failure.invalidText {
                    heldSources[id] = HeldSource(anchor: anchor, checkedRevision: project.editRevision)
                    states[document.path] = try OverleafLive.State(key: key, base: remote, local: remote.text)
                }
                paths[id] = document.path
            }
            connected = true; connecting = false
            let now = Date()
            connectedAt = now
            lastConfirmedAt = now
            reader = Task { [weak self] in
                if let id = await channel.beginPresence(), let owner = self, owner.epoch == attempt,
                   let project = owner.project {
                    project.collaborators.start(id: id, editor: project.sourceEditor) { [weak self] in
                        await self?.publishCursor(attempt: attempt)
                    }
                }
                for await event in channel.events {
                    guard let self, self.epoch == attempt else { return }
                    do { try await self.receive(event, channel: channel, attempt: attempt) }
                    catch { await self.close(error: error, attempt: attempt); return }
                }
                await self?.close(error: OverleafLiveWire.Failure.disconnected, attempt: attempt)
            }
            notify()
            edited()
        } catch { await close(error: error, attempt: attempt) }
    }

    private func snapshots(for documents: [String], channel: any OverleafLiveChannel) async throws -> [String: OverleafLive.Snapshot] {
        try await withThrowingTaskGroup(of: (String, OverleafLive.Snapshot).self) { group in
            var remaining = documents.makeIterator()
            for _ in 0..<DocumentWorkerPool.limit {
                guard let item = remaining.next() else { break }
                group.addTask { (item, try await channel.join(item)) }
            }
            var result: [String: OverleafLive.Snapshot] = [:], bytes = 0
            for try await (id, snapshot) in group {
                bytes += snapshot.text.utf8.count
                guard bytes <= OverleafSourceFiles.byteLimit else { throw OverleafLiveWire.Failure.changedTree }
                result[id] = snapshot
                if let item = remaining.next() { group.addTask { (item, try await channel.join(item)) } }
            }
            return result
        }
    }

    func edited() {
        if let project, let remoteFilePaths, project.fileRevision != fileRevision {
            let localPaths = Set(project.treeFiles).union(project.treeFolders)
            updateLocalFileStatus(project)
            // Extra local files need a status update, but don't invalidate open server documents.
            let deletions = ((try? OverleafFileChanges.read(project.root)) ?? [:]).filter { $0.value.after == nil }.keys
            if remoteFilePaths.subtracting(deletions).isSubset(of: localPaths) { fileRevision = project.fileRevision }
        }
        notify()
        guard connected, !updatingTree, sender == nil, activePath == nil, let project,
              hasSendableChanges(in: project) || project.fileRevision != fileRevision else { return }
        scheduleSend(after: .milliseconds(500))
    }

    private func needsSend(_ path: String, state: OverleafLive.State, in project: TeXProject) -> Bool {
        if let held = heldSources[state.key.document] { return held.checkedRevision != project.editRevision }
        return !SourceDigest.same(project.buffers[path], state.base.text)
    }

    private func hasSendableChanges(in project: TeXProject) -> Bool {
        states.contains { needsSend($0.key, state: $0.value, in: project) }
    }

    func checkLocalAttachments(force: Bool = false) async {
        guard let project, !remoteAttachmentDigests.isEmpty else { return }
        let root = project.root, expected = remoteAttachmentDigests, attempt = epoch, scan = UUID()
        let cached = force ? [:] : localAttachments
        attachmentScan = scan
        let measured = try? await OverleafLiveAttachmentScan.scan(paths: expected.keys.sorted(), root: root, cached: cached)
        guard let measured, !Task.isCancelled, epoch == attempt, attachmentScan == scan, project.root == root,
              remoteAttachmentDigests == expected else { return }
        let changed = localAttachments.count != measured.count ||
            measured.contains { localAttachments[$0.key]?.digest != $0.value.digest }
        localAttachments = measured
        updateLocalFileStatus(project)
        if connected, changed {
            project.attachmentContentsChanged()
            edited()
            return
        }
        notify()
    }

    var reviewableAttachmentPaths: [String] {
        localFileChangePaths.filter { remoteAttachmentDigests[$0] != nil }
    }

    func reviewAttachment(_ path: String) async throws -> OverleafFileChanges.Review {
        guard connected, !syncingFiles, let project, let tree,
              let file = try tree.files().first(where: { $0.value.path == path && $0.value.kind == .file }) else {
            throw OverleafGit.Failure("This file is unavailable. Reconnect to Overleaf and try again.")
        }
        let attempt = epoch, root = project.root
        let target = try TeXFileSystem.url(path, root: root)
        let local = try OverleafFileChanges.localContents(target)
        let queued = try OverleafFileChanges.read(root)[path]
        guard let remote = try await loadAttachments([path], connection)[path] else {
            throw OverleafSourceFiles.Failure.uncertain
        }
        try check(attempt)
        guard !syncingFiles, try self.tree?.files()[file.key] == file.value,
              try OverleafFileChanges.localContents(target) == local,
              try OverleafFileChanges.read(root)[path] == queued else { throw OverleafSourceFiles.Failure.stale }
        return .init(path: path, entity: file.key, local: local, overleaf: remote, queued: queued)
    }

    func resolveAttachment(_ review: OverleafFileChanges.Review, useLocal: Bool) async throws {
        try await resolveAttachment(.init(path: review.path, revision: review.fingerprint().revision, keep: useLocal ? .local : .overleaf))
    }

    func resolveAttachment(_ decision: OverleafFileChanges.Resolution) async throws {
        guard let project, let channel = socket else { throw OverleafSourceFiles.Failure.stale }
        let attempt = epoch, root = project.root, path = decision.path
        let review = try await reviewAttachment(path)
        let fingerprint = try await review.fingerprint()
        guard fingerprint.revision == decision.revision else {
            throw OverleafGit.Failure("This file changed during review. Check the new copies.")
        }
        try check(attempt)
        guard !syncingFiles, project.root == root,
              try OverleafFileChanges.read(root)[path] == review.queued else { throw OverleafSourceFiles.Failure.stale }
        let useLocal = decision.keep == .local
        guard let tree, try tree.files()[review.entity]?.path == path else { throw OverleafSourceFiles.Failure.stale }
        let target = try TeXFileSystem.url(path, root: root)
        if useLocal {
            guard try OverleafFileChanges.localContents(target) == review.local else { throw OverleafSourceFiles.Failure.stale }
            _ = try OverleafDraft.keepRecoveryCopy(path: path, contents: review.overleaf, root: root)
            try OverleafFileChanges.set(.init(before: fingerprint.overleaf, after: fingerprint.local), at: path, root: root)
            updateLocalFileStatus(project)
        } else {
            if let local = review.local { _ = try OverleafDraft.keepRecoveryCopy(path: path, contents: local, root: root) }
            try StorageFileAccess.replace(target, with: review.overleaf) { coordinated in
                guard try OverleafFileChanges.localContents(coordinated) == review.local else {
                    throw OverleafSourceFiles.Failure.stale
                }
            }
            try OverleafFileChanges.set(nil, at: path, root: root)
            project.attachmentContentsChanged()
            try await updateTree(tree, channel: channel, attempt: attempt, refreshedFiles: [review.entity],
                                 downloaded: [path: review.overleaf])
        }
        recoveredDraftsDirectory = try OverleafDraft.recoveredCopies(root)
        fileChangeIssue = nil
        fileWriteRetryAt = .distantPast
        notify()
    }

    func publishLocalFileChanges() async {
        guard connected, !syncingFiles, !Task.isCancelled, Date() >= fileWriteRetryAt,
              let project, let tree, activePath == nil, !project.dirty else { return }
        let root = project.root, attempt = epoch
        let queued: [String: OverleafFileChanges.Change]
        do { queued = try OverleafFileChanges.read(root) }
        catch { fileChangeIssue = error.localizedDescription; notify(); return }
        hasQueuedFileChanges = !queued.isEmpty
        guard !queued.isEmpty else {
            if fileChangeIssue != nil { fileChangeIssue = nil; notify() }
            return
        }
        publishingFiles = true
        notify()
        defer {
            publishingFiles = false
            if let remaining = try? OverleafFileChanges.read(root) { hasQueuedFileChanges = !remaining.isEmpty }
            notify()
        }
        var blocked: [String] = []
        do {
            let remote = try tree.files()
            let byPath = Dictionary(uniqueKeysWithValues: remote.map { ($0.value.path, $0.key) })
            for (path, change) in queued.sorted(by: { $0.key < $1.key }) {
                try check(attempt)
                guard treeUpdate == nil else { return }
                let target = try TeXFileSystem.url(path, root: root)
                let id = byPath[path]
                var current: Data?
                if let id {
                    guard remote[id]?.kind == .file else { blocked.append(path); continue }
                    current = try await loadAttachments([path], connection)[path]
                    guard current != nil else { throw OverleafSourceFiles.Failure.uncertain }
                }
                try check(attempt)
                guard attachmentTree == nil, !updatingTree,
                      try OverleafFileChanges.read(root)[path] == change,
                      try self.tree?.files().first(where: { $0.value.path == path })?.key == id else { continue }
                let bytes = try OverleafFileChanges.localContents(target)
                let localDigest = try bytes.map(OverleafLiveAttachmentScan.digest)
                guard change.matchesLocal(localDigest) else {
                    if localDigest == change.before {
                        try OverleafFileChanges.set(nil, at: path, root: root)
                    } else { blocked.append(path) }
                    continue
                }
                switch change.compare(remote: try current.map(OverleafLiveAttachmentScan.digest)) {
                case .confirmed:
                    if let id, let current, let activeTree = self.tree {
                        guard let channel = socket else { throw CancellationError() }
                        try await updateTree(activeTree, channel: channel, attempt: attempt, refreshedFiles: [id],
                                             downloaded: [path: current])
                    }
                    guard try OverleafFileChanges.read(root)[path] == change else { continue }
                    try OverleafFileChanges.set(nil, at: path, root: root)
                case .conflict:
                    blocked.append(path)
                case .send:
                    guard let id, let folder = tree.parent(of: id) else { blocked.append(path); continue }
                    try await writeAttachment(connection, id, folder, target.lastPathComponent, bytes)
                    try check(attempt)
                    // Rejoin for the authoritative tree. An acknowledged request alone does not clear the journal.
                    await close(error: nil, attempt: attempt)
                    publishingFiles = false
                    await start()
                    return
                }
            }
            fileChangeIssue = blocked.first.map { "Check the Overleaf version of “\($0)”. Your local change is kept." }
            if !blocked.isEmpty { fileWriteRetryAt = Date().addingTimeInterval(30) }
            await checkLocalAttachments(force: true)
        } catch is CancellationError {
            return
        } catch {
            fileWriteRetryAt = Date().addingTimeInterval(30)
            fileChangeIssue = error.localizedDescription
            // A dropped reply might follow a completed write. Rejoin before considering another write.
            if connected, epoch == attempt {
                await close(error: nil, attempt: attempt)
                publishingFiles = false
                await start()
            }
        }
    }

    private func updateLocalFileStatus(_ project: TeXProject) {
        let localPaths = Set(project.treeFiles).union(project.treeFolders)
        if let queued = try? OverleafFileChanges.read(project.root) { hasQueuedFileChanges = !queued.isEmpty }
        guard let remoteFilePaths else { return }
        let changedAttachments = remoteAttachmentDigests.keys.filter {
            localAttachments[$0]?.digest != remoteAttachmentDigests[$0]
        }
        localFileChangePaths = localPaths.symmetricDifference(remoteFilePaths).union(changedAttachments).sorted()
    }

    func finishPendingEdits() async {
        let attempt = epoch
        let until = ContinuousClock.now.advanced(by: .seconds(3))
        while connected, epoch == attempt, let project, activePath != nil || hasSendableChanges(in: project),
              !Task.isCancelled, ContinuousClock.now < until {
            if activePath == nil {
                sender?.cancel()
                scheduleSend(after: .zero)
            }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
    }

    private func scheduleSend(after delay: Duration) {
        let attempt = epoch
        sender = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, self.epoch == attempt else { return }
            self.sender = nil
            await self.flush(attempt: attempt)
        }
    }

    private func flush(attempt: UUID) async {
        guard let project, let socket, !updatingTree, activePath == nil else { return }
        do {
            try check(attempt)
            guard project.fileRevision == fileRevision else { throw OverleafLiveWire.Failure.changedTree }
            for path in states.keys.sorted() where path != refreshingPath {
                guard var state = states[path], needsSend(path, state: state, in: project),
                      var local = project.buffers[path], var expectedDisk = project.savedSource(path) else { continue }
                let id = state.key.document
                let update: OverleafLive.Submission?
                do {
                    if let held = heldSources[id] {
                        let merged = try Self.reconcile(anchor: held.anchor, local: local, remote: state.base)
                        let rebased = try OverleafLive.State(key: state.key, base: state.base, local: merged.text)
                        // Keep the old merge ancestor on disk until the reconciled source is installed.
                        try install(path, local: local, expectedDisk: expectedDisk, state: rebased, recoverLocal: merged.recovered)
                        heldSources[id] = nil
                        state = rebased; local = merged.text; expectedDisk = merged.text
                    }
                    update = try state.submission(for: local)
                } catch OverleafSource.Failure.invalidText {
                    let anchor = heldSources[id]?.anchor ?? .checkpoint(state.checkpoint(for: path))
                    heldSources[id] = HeldSource(anchor: anchor, checkedRevision: project.editRevision)
                    continue
                }
                guard let update else { continue }
                try install(path, local: local, expectedDisk: expectedDisk, state: state)
                try await submit(update, path: path, over: socket, attempt: attempt)
                return
            }
            if pending == 0 { lastConfirmedAt = Date() }
            notify()
        } catch { await close(error: error, attempt: attempt) }
    }

    private func submit(_ update: OverleafLive.Submission, path: String, over socket: any OverleafLiveChannel, attempt: UUID) async throws {
        activePath = path; sawConcurrentUpdate = false
        notify()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            await self?.close(error: OverleafLiveWire.Failure.uncertain, attempt: attempt)
        }
        try await socket.submit(update)
    }

    func publishCursor(attempt: UUID? = nil, force: Bool = false) async {
        guard attempt == nil || attempt == epoch, connected, presenceVisible, mayStart(), !NetworkAccess.offline,
              library?.offlineMode == false, library?.hasNetwork == true, let project, let socket,
              let state = states[project.selected], heldSources[state.key.document] == nil,
              let position = project.collaborators.position(document: state.key.document, path: project.selected, force: force) else { return }
        await socket.sharePosition(position)
    }

    private func receive(_ event: OverleafLiveSocket.Event, channel: any OverleafLiveChannel, attempt: UUID) async throws {
        try check(attempt)
        if event.name == "remileDisconnected" { throw event.failure ?? OverleafLiveWire.Failure.disconnected }
        if event.name == "clientTracking.refresh" {
            Task { [weak self] in await self?.publishCursor(attempt: attempt, force: true) }
            return
        }
        if event.name.hasPrefix("clientTracking.") || event.name == "remileParticipants" {
            if let project {
                project.collaborators.receive(event, paths: paths, buffers: project.buffers) { states[$0]?.base.text }
            }
            return
        }
        if OverleafLiveTree.eventNames.contains(event.name) {
            guard var next = attachmentTree ?? tree else { throw OverleafLiveWire.Failure.changedTree }
            let refreshedFile = try next.apply(event)
            if let refreshedFile {
                _ = try next.files()
                attachmentIDs.insert(refreshedFile)
                attachmentTree = next; attachmentRevision = UUID()
                startAttachments(channel: channel, attempt: attempt)
            } else {
                let refresh = attachmentIDs
                cancelAttachments()
                try await updateTree(next, channel: channel, attempt: attempt, refreshedFiles: refresh)
                edited()
            }
            return
        }
        guard event.name == "otUpdateApplied", let update = event.args.first, let id = update["doc"].string,
              let path = paths[id], let state = states[path], let version = update["v"].integer else { return }
        defer { if epoch == attempt, refreshingPath == path { refreshingPath = nil } }
        guard version >= state.base.version else { return }
        guard version < Int.max else { throw OverleafLive.Failure.staleSnapshot }
        let remote: OverleafLive.Snapshot
        let confirmedExactEdit: Bool
        if let sent = state.inFlight {
            if update["meta"] != .null || update["op"].array?.isEmpty == false {
                sawConcurrentUpdate = true
                return
            }
            guard update["op"] == .null || update["op"].array?.isEmpty == true else {
                throw OverleafLiveWire.Failure.protocolMismatch
            }
            // Only the sender's applied event without operations confirms an unchanged base.
            confirmedExactEdit = update["op"] == .null && version == sent.baseVersion && !sawConcurrentUpdate
            if confirmedExactEdit {
                remote = .init(version: version + 1, text: sent.after)
            } else {
                remote = try await refreshDocument(id, path: path, after: sent.baseVersion, channel: channel, attempt: attempt)
            }
            deadline?.cancel(); deadline = nil; activePath = nil; sawConcurrentUpdate = false
        } else {
            confirmedExactEdit = false
            if version == state.base.version, let operations = update["op"].array {
                remote = .init(version: version + 1, text: try OverleafLiveText.applying(operations, to: state.base.text))
            } else {
                remote = try await refreshDocument(id, path: path, after: version, channel: channel, attempt: attempt)
            }
        }
        guard let project, project.fileRevision == fileRevision,
              let local = project.buffers[path], let expectedDisk = project.savedSource(path) else { throw OverleafLiveWire.Failure.changedTree }
        if var held = heldSources[id] {
            states[path] = try OverleafLive.State(key: state.key, base: remote, local: remote.text)
            held.checkedRevision = nil
            heldSources[id] = held
        } else {
            try remote.validate()
            do {
                let merged = confirmedExactEdit ? (text: local, recovered: false)
                    : try Self.reconcile(base: state.base, local: local, remote: remote, pending: state.inFlight)
                let next = try OverleafLive.State(key: state.key, base: remote, local: merged.text)
                try install(path, local: local, expectedDisk: expectedDisk, state: next, recoverLocal: merged.recovered)
            } catch OverleafSource.Failure.invalidText {
                heldSources[id] = HeldSource(anchor: .checkpoint(state.checkpoint(for: path)), checkedRevision: project.editRevision)
                states[path] = try OverleafLive.State(key: state.key, base: remote, local: remote.text)
            }
        }
        if pending == 0 { lastConfirmedAt = Date() }
        edited()
    }

    private func refreshDocument(_ id: String, path: String, after version: Int,
                                 channel: any OverleafLiveChannel, attempt: UUID) async throws -> OverleafLive.Snapshot {
        refreshingPath = path
        try await channel.leave(id)
        let remote = try await channel.join(id)
        try check(attempt)
        guard remote.version > version else { throw OverleafLive.Failure.staleSnapshot }
        return remote
    }

    private func startAttachments(channel: any OverleafLiveChannel, attempt: UUID) {
        guard attachmentTask == nil else { return }
        attachmentTask = Task { [weak self] in
            guard let self else { return }
            var transferRetries = 0
            do {
                while let next = self.attachmentTree {
                    try self.check(attempt)
                    let revision = self.attachmentRevision
                    let ids = self.attachmentIDs
                    let previous = try self.tree?.files() ?? [:]
                    let paths = Set(try next.files().compactMap { id, file in
                        file.attachment && (previous[id] != file || ids.contains(id)) ? file.path : nil
                    })
                    let data: [String: Data]
                    do {
                        data = paths.isEmpty ? [:] : try await self.loadAttachments(paths, self.connection)
                    } catch {
                        try self.check(attempt)
                        guard OverleafLiveDownload.canRetryTransfer(error), transferRetries < 2 else { throw error }
                        transferRetries += 1
                        try await Task.sleep(for: .seconds(transferRetries == 1 ? 2 : 8))
                        continue
                    }
                    transferRetries = 0
                    try await self.waitForTreeInstall(attempt)
                    guard revision == self.attachmentRevision else { continue }
                    try await self.updateTree(next, channel: channel, attempt: attempt, refreshedFiles: ids, downloaded: data)
                    if revision == self.attachmentRevision {
                        self.attachmentTree = nil; self.attachmentIDs.removeAll()
                    }
                    self.issue = nil
                    if self.attachmentTree == nil, self.pending == 0 { self.lastConfirmedAt = Date() }
                    self.edited()
                }
                self.attachmentTask = nil
                self.notify()
            } catch {
                guard !Task.isCancelled, self.epoch == attempt else { return }
                self.attachmentTask = nil
                self.issue = error.localizedDescription
                self.notify()
            }
        }
        notify()
    }

    private func cancelAttachments() {
        attachmentTask?.cancel(); attachmentTask = nil
        attachmentTree = nil; attachmentIDs.removeAll(); attachmentRevision = UUID()
    }

    private func waitForTreeInstall(_ attempt: UUID) async throws {
        while project?.compiling == true || project?.isComposingSource?() == true {
            try check(attempt)
            try await Task.sleep(for: .milliseconds(50))
        }
        try check(attempt)
    }

    private var treeURL: URL {
        journal.appendingPathComponent("Trees").appendingPathComponent(connection.profileID.uuidString)
            .appendingPathComponent(connection.projectID + ".json")
    }

    private func updateTree(_ next: OverleafLiveTree, channel: any OverleafLiveChannel, attempt: UUID,
                            initial: [String: OverleafLive.Snapshot]? = nil, refreshedFiles: Set<String> = [],
                            downloaded: [String: Data]? = nil) async throws {
        guard let project else { throw CancellationError() }
        let update = UUID()
        treeUpdate = update
        if initial == nil { notify() }
        defer {
            if treeUpdate == update { treeUpdate = nil }
        }
        let previous = try tree?.files() ?? [:]
        let previousDigests = tree?.attachmentDigests ?? [:]
        let current = try next.files()
        let queued = try OverleafFileChanges.read(project.root)
        guard current.values.contains(where: \.text), current.values.filter(\.text).count <= 256 else {
            throw OverleafLiveWire.Failure.changedTree
        }
        let changed = current.filter { id, file in
            file != previous[id] || refreshedFiles.contains(id) ||
                (initial != nil && file.kind != .folder && !project.treeFiles.contains(file.path))
        }
        let oldFolders = Set(previous.values.filter { $0.kind == .folder }.map(\.path))
        let newFolders = Set(current.values.filter { $0.kind == .folder }.map(\.path))
        let attachments = Set(current.compactMap { id, file in
            file.attachment && (changed[id] != nil || previousDigests[id] == nil) ? file.path : nil
        })
        let receivedAttachments: [String: Data]
        if let downloaded { receivedAttachments = downloaded }
        else { receivedAttachments = attachments.isEmpty ? [:] : try await loadAttachments(attachments, connection) }
        try check(attempt)
        guard Set(receivedAttachments.keys) == attachments else { throw OverleafLiveWire.Failure.changedTree }
        let downloadedDigests: [String: String]
        if receivedAttachments.isEmpty { downloadedDigests = [:] }
        else {
            let worker = Task.detached(priority: .utility) {
                try receivedAttachments.mapValues(OverleafLiveAttachmentScan.digest)
            }
            downloadedDigests = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        }
        try check(attempt)
        var remoteText = initial ?? [:]
        if initial == nil {
            for (id, file) in changed where file.text && (previous[id]?.text != true || states[previous[id]?.path ?? ""] == nil) {
                remoteText[id] = try await channel.join(id)
                try check(attempt)
            }
        }

        let oldByPath = Dictionary(uniqueKeysWithValues: previous.map { ($0.value.path, $0.key) })
        func needsSourceInstall(_ id: String, _ file: OverleafLiveTree.File) -> Bool {
            file.text && remoteText[id] != nil && (initial == nil || project.buffers[file.path] == nil
                || (tree != nil && previous[id] == nil) || oldByPath[file.path].map { $0 != id } == true)
        }
        let changesFiles = !attachments.isEmpty || current.contains { needsSourceInstall($0.key, $0.value) }
            || previous.contains { current[$0.key] != $0.value } || !newFolders.isSubset(of: project.treeFolders)
        if downloaded == nil, changesFiles { try await waitForTreeInstall(attempt) }
        let currentPaths = Set(current.values.filter { $0.kind != .folder }.map(\.path))
        var pathsToWrite = Set<String>(), filesToWrite: [String: Data] = [:], moved: [String: String] = [:]
        var nextStates: [String: OverleafLive.State] = [:]
        for (id, file) in current where file.text {
            let old = previous[id]
            if let old, old.text, let oldState = states[old.path] { nextStates[file.path] = oldState }
            if let old, old.text, !SourceDigest.same(old.path, file.path), let local = project.buffers[old.path] {
                guard !currentPaths.contains(old.path) else { throw OverleafLiveWire.Failure.changedTree }
                pathsToWrite.insert(file.path)
                filesToWrite[file.path] = Data(local.utf8)
                moved[old.path] = file.path
            } else if let snapshot = remoteText[id], needsSourceInstall(id, file) {
                pathsToWrite.insert(file.path)
                filesToWrite[file.path] = Data(snapshot.text.utf8)
                if initial == nil {
                    let key = OverleafLive.Key(profile: connection.profileID, project: connection.projectID, document: id)
                    nextStates[file.path] = try OverleafLive.State(key: key, base: snapshot, local: snapshot.text)
                }
            }
        }
        var attachmentDigests: [String: String] = [:], attachmentPaths: [String: String] = [:]
        for (id, file) in current where file.attachment {
            let path = file.path
            guard let digest = downloadedDigests[path] ?? previousDigests[id] else { throw OverleafLiveWire.Failure.changedTree }
            attachmentDigests[id] = digest
            attachmentPaths[path] = digest
            guard let data = receivedAttachments[path], queued[path] == nil else { continue }
            let present = project.treeFiles.contains(path)
            let firstBaseline = previousDigests[id] == nil && (tree == nil || previous[id] == file)
            let unchangedRemote = previous[id]?.path == path && previousDigests[id] == digest
            // Learning or rechecking the same remote file must not replace an existing local edit.
            if present, firstBaseline || unchangedRemote { continue }
            if present, let previousID = oldByPath[path], let baseline = previousDigests[previousID],
               let local = try OverleafFileChanges.localContents(TeXFileSystem.url(path, root: project.root)) {
                let localDigest = try OverleafLiveAttachmentScan.digest(local)
                if localDigest != baseline && localDigest != digest { continue }
            }
            pathsToWrite.insert(path); filesToWrite[path] = data
        }
        for file in previous.values where file.kind != .folder && !currentPaths.contains(file.path) && queued[file.path] == nil {
            pathsToWrite.insert(file.path)
        }

        var expectedDisk: [String: Data] = [:]
        for path in pathsToWrite {
            let url = try TeXFileSystem.url(path, root: project.root)
            guard url.resolvingSymlinksInPath() == url.standardizedFileURL else { throw OverleafSourceFiles.Failure.stale }
            if FileManager.default.fileExists(atPath: url.path) {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= OverleafSourceFiles.fileLimit else {
                    throw OverleafSourceFiles.Failure.stale
                }
                expectedDisk[path] = try Data(contentsOf: url)
            }
            let local = project.buffers[path].map { Data($0.utf8) }
            if let data = expectedDisk[path], data != filesToWrite[path], data != local,
               project.savedSource(path).map({ Data($0.utf8) }) != data {
                _ = try OverleafDraft.keepRecoveryCopy(path: path, contents: data, root: project.root)
                recoveredDraftsDirectory = try OverleafDraft.recoveredCopies(project.root)
            }
            let knownClean = states[path].map { $0.inFlight == nil && Data($0.base.text.utf8) == local } == true
            if let local, local != filesToWrite[path], moved[path] == nil, !knownClean {
                _ = try OverleafDraft.keepRecoveryCopy(path: path, contents: local, root: project.root)
                recoveredDraftsDirectory = try OverleafDraft.recoveredCopies(project.root)
            }
        }
        let plan = TeXProject.LiveFileInstall(root: project.root, editRevision: project.editRevision, fileRevision: project.fileRevision,
                                              expectedDisk: expectedDisk, result: filesToWrite, paths: pathsToWrite, moved: moved,
                                              matchesRemote: false, recoveredDrafts: [])
        try project.installLiveFiles(plan, addedFolders: newFolders.subtracting(project.treeFolders), removedFolders: oldFolders.subtracting(newFolders))
        remoteFilePaths = currentPaths.union(newFolders)
        remoteAttachmentDigests = attachmentPaths
        localAttachments = localAttachments.filter { attachmentPaths[$0.key] != nil }
        updateLocalFileStatus(project)
        fileRevision = project.fileRevision
        if initial == nil {
            if let path = activePath {
                let currentPath = moved[path] ?? path
                if nextStates[currentPath]?.inFlight != nil { activePath = currentPath }
                else { deadline?.cancel(); deadline = nil; activePath = nil; sawConcurrentUpdate = false }
            }
            states = nextStates
            paths = current.filter { $0.value.text }.mapValues(\.path)
            project.collaborators.remap(paths: paths)
            heldSources = heldSources.filter { paths[$0.key] != nil }
            for path in moved.values {
                guard let state = states[path] else { continue }
                let checkpoint: OverleafLive.Checkpoint
                if let held = heldSources[state.key.document] {
                    guard case .checkpoint(let saved) = held.anchor else { continue }
                    checkpoint = .init(key: saved.key, base: saved.base, local: saved.local, inFlight: saved.inFlight, path: path)
                } else {
                    checkpoint = state.checkpoint(for: path)
                }
                try OverleafLiveJournal.save(checkpoint, to: checkpointURL(state.key))
            }
        }
        var next = next
        next.attachmentDigests = attachmentDigests
        if current != previous || tree?.attachmentDigests != next.attachmentDigests {
            try FileManager.default.createDirectory(at: treeURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(next)
            guard data.count <= 8_000_000 else { throw OverleafLiveWire.Failure.changedTree }
            try data.write(to: treeURL, options: .atomic)
        }
        tree = next
        await checkLocalAttachments()
        try check(attempt)
    }

    private static func confirms(_ pending: OverleafLive.Submission, basedOn base: OverleafLive.Snapshot,
                                 remote: OverleafLive.Snapshot) -> Bool {
        guard remote.version > pending.baseVersion else { return false }
        if remote.text.utf8.elementsEqual(pending.after.utf8) { return true }
        // A collaborator can edit before the confirmation snapshot arrives.
        // Accept it only if reapplying our edit would leave the snapshot byte-for-byte unchanged.
        guard let combined = try? OverleafSourceText.merge(base: base.text, local: pending.after, remote: remote.text) else { return false }
        return combined.utf8.elementsEqual(remote.text.utf8)
    }

    private static func reconcile(base: OverleafLive.Snapshot, local: String, remote: OverleafLive.Snapshot,
                                  pending: OverleafLive.Submission?) throws -> (text: String, recovered: Bool) {
        try remote.validate()
        guard remote.version >= base.version,
              remote.version > base.version || remote.text.utf8.elementsEqual(base.text.utf8) else {
            throw OverleafLive.Failure.staleSnapshot
        }
        guard let pending else {
            return try OverleafSourceText.mergePreferringRemote(base: base.text, local: local, remote: remote.text)
        }
        let submittedEditIsVisible = confirms(pending, basedOn: base, remote: remote)
        let previousVersionIsStillCurrent = remote.version == base.version
        // A fresh revision permits a new rebased edit. With the old revision still current,
        // keep the unconfirmed submission as a draft and only consider edits made after it.
        let mergeBase = submittedEditIsVisible || previousVersionIsStillCurrent ? pending.after : base.text
        let merged = try OverleafSourceText.mergePreferringRemote(base: mergeBase, local: local, remote: remote.text)
        return (merged.text, merged.recovered || previousVersionIsStillCurrent)
    }

    private static func reconcile(anchor: HeldSource.Anchor, local: String, remote: OverleafLive.Snapshot) throws -> (text: String, recovered: Bool) {
        switch anchor {
        case .checkpoint(let saved):
            return try reconcile(base: saved.base, local: local, remote: remote, pending: saved.inFlight)
        case .disk(let base?):
            if SourceDigest.same(base, remote.text) { return (local, false) }
            let result = try OverleafSourceText.mergePreferringRemote(base: base, local: local, remote: remote.text)
            return (result.text, true)
        case .disk(nil):
            // Without a shared ancestor, retain the edit as a recovery copy instead of publishing it.
            try OverleafSource.validate(local)
            return (remote.text, !SourceDigest.same(local, remote.text))
        }
    }

    private func install(_ path: String, local: String, expectedDisk: String, state: OverleafLive.State,
                         recoverLocal: Bool = false) throws {
        guard let project else { throw CancellationError() }
        if recoverLocal, !local.utf8.elementsEqual(state.local.utf8) {
            _ = try OverleafDraft.keepRecoveryCopy(path: path, text: local, root: project.root)
            recoveredDraftsDirectory = try OverleafDraft.recoveredCopies(project.root)
        }
        let checkpoint = state.checkpoint(for: path), receipt = checkpointURL(state.key)
        if state.inFlight != nil { try OverleafLiveJournal.save(checkpoint, to: receipt) }
        try project.installLiveSource(path, expected: local, text: state.local, expectedDisk: expectedDisk)
        // Record a received revision after the source write. An interruption must not
        // make overwritten local text look like a new edit against that revision.
        if state.inFlight == nil { try OverleafLiveJournal.save(checkpoint, to: receipt) }
        if project.keepsOverleafDrafts { try OverleafDraft.remove(path, root: project.root) }
        states[path] = state
    }

    private func diskSource(_ path: String, root: URL) throws -> String {
        let url = try TeXFileSystem.url(path, root: root)
        let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              (attributes.fileSize ?? Int.max) <= OverleafDraft.textLimit else { throw OverleafSource.Failure.staleDraft }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func checkpointURL(_ key: OverleafLive.Key) -> URL {
        OverleafLiveJournal.checkpoint(for: key, under: journal)
    }

    private func check(_ attempt: UUID) throws {
        try Task.checkCancellation(); try NetworkAccess.requireOnline()
        guard epoch == attempt, library?.offlineMode == false, library?.hasNetwork == true else { throw CancellationError() }
    }

    func reconnect() async {
        reconnectAttempts = 0
        fileWriteRetryAt = .distantPast
        await publishLocalFileChanges()
        guard connected, let socket else { await start(); return }
        if attachmentTree != nil {
            startAttachments(channel: socket, attempt: epoch)
            await attachmentTask?.value
            return
        }
        let attempt = epoch
        await checkLocalAttachments(force: true)
        guard connected, epoch == attempt, !Task.isCancelled, attachmentTree == nil, let tree else { return }

        // A web upload can change the bytes without a file event reaching this editor.
        let changed = Set(localFileChangePaths)
        guard !changed.isEmpty, let files = try? tree.files() else { return }
        let ids = files.compactMap { id, file in
            file.attachment && changed.contains(file.path) ? id : nil
        }
        guard !ids.isEmpty else { return }
        attachmentIDs.formUnion(ids)
        attachmentTree = tree
        attachmentRevision = UUID()
        startAttachments(channel: socket, attempt: attempt)
        await attachmentTask?.value
    }

    func stop() async { await close(error: nil, attempt: epoch) }

    private func close(error: Error?, attempt: UUID) async {
        guard attempt == epoch else { return }
        let closed = UUID()
        epoch = closed; connected = false; connecting = false
        project?.collaborators.clear()
        if connectedAt.map({ Date().timeIntervalSince($0) >= 60 }) == true {
            reconnectAttempts = 0
        }
        connectedAt = nil
        reconnectTask?.cancel(); reconnectTask = nil
        sender?.cancel(); reader?.cancel(); deadline?.cancel(); cancelAttachments()
        sender = nil; reader = nil; deadline = nil; activePath = nil; refreshingPath = nil; treeUpdate = nil
        issue = error is CancellationError ? nil : error?.localizedDescription
        if case .handshake(let status)? = error as? OverleafLiveWire.Failure {
            if status == 429 { retryAfter = Date().addingTimeInterval(300) }
            if status == 403 { retryAfter = Date().addingTimeInterval(120) }
        }
        let previous = socket; socket = nil
        let previousLease = lease; lease = nil
        if let previous { await previous.stop() }
        if previousLease != nil { library?.liveOwned.remove(connection.id) }
        withExtendedLifetime(previousLease) {}
        if epoch == closed {
            if let wireFailure = error as? OverleafLiveWire.Failure {
                switch wireFailure {
                case .disconnected, .timeout, .uncertain, .changedTree: scheduleReconnect(after: closed)
                default: break
                }
            } else if case .staleSnapshot? = error as? OverleafLive.Failure {
                scheduleReconnect(after: closed)
            }
        }
        notify()
    }

    private func scheduleReconnect(after closed: UUID) {
        guard mayStart(), reconnectAttempts < 2,
              library?.offlineMode == false, library?.hasNetwork == true, !NetworkAccess.offline else { return }
        reconnectAttempts += 1
        let delay = reconnectAttempts == 1 ? 2 : 8
        reconnectTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.epoch == closed else { return }
            self.reconnectTask = nil
            await self.start()
            self.notify()
        }
    }
}

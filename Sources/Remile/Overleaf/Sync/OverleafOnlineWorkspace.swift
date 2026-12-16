import Foundation
import Combine
import SwiftUI

/// One visible-project Git writer with bounded foreground and collaboration checks.
@MainActor final class OverleafOnlineWorkspace: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var connecting = false
    @Published private(set) var connected = false
    @Published private(set) var reconnecting = false
    @Published private(set) var syncingFiles = false
    @Published private(set) var reviewing = false
    nonisolated private static let defaultCollaborationInterval: TimeInterval = 8
    private let transport: String?
    private let collaborationInterval: TimeInterval
    init(transport: String? = nil, collaborationInterval: TimeInterval = defaultCollaborationInterval) {
        self.transport = transport
        self.collaborationInterval = collaborationInterval
    }
    deinit { ticker?.cancel() }
    @Published private(set) var recoveryDirectory: URL?
    @Published private(set) var recoveredDraftsDirectory: URL?
    let recoveredDrafts = PassthroughSubject<[OverleafDraft.Recovery], Never>()
    @Published private(set) var issue: String?
    @Published private(set) var requiresGitReview = false
    @Published private(set) var gitConnectionIssue: String?
    @Published private(set) var hasGitCheckout = false
    @Published private(set) var pauseReason = "Saved locally"
    @Published private(set) var lastConfirmedAt: Date?
    private weak var project: TeXProject?
    private weak var library: OverleafLibrary?
    private var connection: OverleafConnection?
    private var ticker: Task<Void, Never>?
    private var scheduledWake: Date?
    private var visible = true
    @Published private(set) var loadingRemote = true
    private var departure: Task<Void, Never>?
    private var allowsInitialPush = false
    private var generation = UUID()
    private var lastEdit = Date.distantPast
    private var firstEdit: Date?
    private var localSaveDue: Date?
    private var nextCheck = Date.distantPast
    private var failures = 0
    private var serverRetryAt = Date.distantPast
    private var retryConflictAfterRevision: (edit: Int, files: Int)?
    private var unchangedChecks = 0
    private var collaborationUntil = Date.distantPast
    private var lastAttempt = Date.distantPast
    private var gitChecks = 0
    private var lastGitTransfers: [OverleafGit.Transfer] = []
    private var schedulerStarts = 0
    private var confirmedRevision = -1
    private var confirmedFileRevision = -1
    var pendingDocumentCount: Int {
        project.map { $0.editRevision != confirmedRevision || $0.fileRevision != confirmedFileRevision || $0.dirty ? 1 : 0 } ?? 0
    }
    var hasUnconfirmedEdits: Bool {
        project?.dirty == true || (!loadingRemote && pendingDocumentCount > 0)
    }
    var connectionRetriesExhausted: Bool { failures >= 3 && !requiresGitReview }

    var automationStatus: [String: Any] {
        let pending = pendingDocumentCount
        let linked = hasGitCheckout && gitConnectionIssue == nil
        return ["transport": linked ? "git" : "none", "mode": enabled && linked ? "online" : "on-device",
         "enabled": enabled, "connected": connected, "connecting": connecting,
         "reconnecting": reconnecting, "pendingDocuments": pending, "localSaved": project?.dirty == false,
         "syncingFiles": syncingFiles, "confirmed": connected && !loadingRemote && !syncingFiles && pending == 0 && issue == nil,
         "lastConfirmedAt": lastConfirmedAt.map { $0.timeIntervalSince1970 } as Any? ?? NSNull(),
         "reviewRequired": requiresGitReview, "issue": (gitConnectionIssue ?? issue) as Any? ?? NSNull(),
         "schedulerStarts": schedulerStarts, "gitChecks": gitChecks, "nextCheckAt": nextCheck.timeIntervalSince1970,
         "lastGitTransfers": lastGitTransfers.map(\.status)]
    }
    func connectVisible(project: TeXProject, library: OverleafLibrary, connection: OverleafConnection) {
        let connection = library.projects.first { $0.id == connection.id } ?? connection
        library.watchReachability()
        let starting = !enabled
        if starting { requireRemoteCache() }
        self.project = project; self.library = library; self.connection = connection
        visible = true; enabled = true
        hasGitCheckout = OverleafGit.hasCheckout(project.root)
        gitConnectionIssue = nil
        project.keepsOverleafDrafts = true
        project.overleafEditingLocked = loadingRemote
        if project.dirty { localSaveDue = Date().addingTimeInterval(1) }
        foregrounded()
    }
    func start(project: TeXProject, library: OverleafLibrary, connection: OverleafConnection) async {
        connectVisible(project: project, library: library, connection: connection)
        nextCheck = .distantPast
    }
    func edited() {
        guard pendingDocumentCount > 0 else { return }
        if requiresGitReview, let revision = retryConflictAfterRevision, let project,
           project.editRevision != revision.edit || project.fileRevision != revision.files {
            requiresGitReview = false; issue = nil; retryConflictAfterRevision = nil
            // New writing can remove a transient overlap. Keep the existing
            // request floor and backoff instead of requiring a comparison click.
        }
        lastEdit = Date(); if firstEdit == nil { firstEdit = lastEdit }
        collaborationUntil = lastEdit.addingTimeInterval(45)
        if project?.dirty == true, localSaveDue == nil { localSaveDue = lastEdit.addingTimeInterval(1) }
        if !connecting, let delay = nextDelay() {
            // Keep the existing sleeper unless this edit needs an earlier attempt.
            // Later keystrokes are coalesced at the one-second scheduler resolution.
            let deadline = Date().addingTimeInterval(delay)
            if scheduledWake.map({ $0.timeIntervalSince(deadline) >= 1 }) ?? true { wake() }
        }
    }
    func compilingSource() {
        guard enabled, visible, !loadingRemote, failures == 0 else { return }
        let now = Date()
        nextCheck = min(nextCheck, max(now, lastAttempt.addingTimeInterval(collaborationInterval)))
        if !connecting { wake() }
    }
    func setVisible(_ value: Bool) {
        visible = value
        if value { foregrounded() }
        else {
            if !connecting { ticker?.cancel(); ticker = nil; scheduledWake = nil }
            if hasUnconfirmedEdits { startDepartureSync() }
        }
    }

    private func startDepartureSync() {
        guard departure == nil, enabled, !loadingRemote, hasUnconfirmedEdits else { return }
        departure = Task { [weak self] in
            guard let self else { return }
            defer { departure = nil }
            while connecting && enabled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            if hasUnconfirmedEdits { await flush(force: true, departing: true) }
        }
    }

    func finishPendingEdits() async {
        startDepartureSync()
        let task = departure
        await withTaskCancellationHandler { await task?.value } onCancel: { task?.cancel() }
    }

    func reopen() { setVisible(true) }
    var canConnectGit: Bool {
        guard let connection, let library, !hasGitCheckout else { return false }
        return library.allowsGit(connection.profileID)
    }
    private func requireRemoteCache() {
        generation = UUID()
        loadingRemote = true
        allowsInitialPush = false
        connected = false
        lastConfirmedAt = nil
        confirmedRevision = -1; confirmedFileRevision = -1
        requiresGitReview = false; issue = nil; retryConflictAfterRevision = nil
        firstEdit = nil; localSaveDue = nil; nextCheck = .distantPast
        project?.overleafEditingLocked = true
    }
    func foregrounded() {
        guard visible, enabled else { return }
        if connecting { startTicker(); return }
        if failures == 0 {
            let now = Date()
            nextCheck = min(nextCheck, Self.foregroundDeadline(now: now, attempt: lastAttempt))
        }
        wake()
    }
    static func foregroundDeadline(now: Date, attempt: Date) -> Date {
        max(now, attempt.addingTimeInterval(15))
    }
    static func remoteDelay(unchangedChecks: Int, activeUntil: Date, now: Date,
                            collaborationInterval: TimeInterval = defaultCollaborationInterval) -> TimeInterval {
        now < activeUntil ? collaborationInterval : idleDelay(unchangedChecks: unchangedChecks)
    }
    private func scheduleAfterSync(remoteChanged: Bool, installed: Bool) {
        let now = Date()
        if remoteChanged { collaborationUntil = now.addingTimeInterval(45) }
        unchangedChecks = !installed && !remoteChanged && now >= collaborationUntil ? min(2, unchangedChecks + 1) : 0
        failures = 0
        serverRetryAt = .distantPast
        let delay = installed || pendingDocumentCount > 0 ? collaborationInterval
            : Self.remoteDelay(unchangedChecks: unchangedChecks, activeUntil: collaborationUntil, now: now,
                               collaborationInterval: collaborationInterval)
        nextCheck = now.addingTimeInterval(delay)
    }
    private func startTicker() {
        guard visible, enabled, ticker == nil else { return }
        schedulerStarts += 1
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.scheduledWake = nil
                await self?.flush()
                guard !Task.isCancelled else { return }
                guard let delay = self?.nextDelay() else { self?.ticker = nil; return }
                self?.scheduledWake = Date().addingTimeInterval(delay)
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }
    private func wake() { ticker?.cancel(); ticker = nil; scheduledWake = nil; startTicker() }
    static func idleDelay(unchangedChecks: Int) -> TimeInterval {
        unchangedChecks < 2 ? 30 : 60
    }
    static func editDeadline(first: Date, last: Date, attempt: Date,
                             collaborationInterval: TimeInterval = defaultCollaborationInterval) -> Date {
        let ready = min(last.addingTimeInterval(1), first.addingTimeInterval(collaborationInterval))
        return max(ready, attempt.addingTimeInterval(collaborationInterval))
    }
    private func nextDelay() -> TimeInterval? {
        guard visible else { return nil }
        if loadingRemote { return max(1, nextCheck.timeIntervalSinceNow) }
        if !loadingRemote, project?.dirty == true, let localSaveDue { return max(1, localSaveDue.timeIntervalSinceNow) }
        guard gitConnectionIssue == nil, hasGitCheckout else { return nil }
        guard project != nil, !requiresGitReview, library?.offlineMode == false, !NetworkAccess.offline, library?.hasNetwork == true else { return nil }
        if library?.busy == true || library?.review != nil || connection.map({ library?.liveOwned.contains($0.id) == true }) == true { return 15 }
        let deadline: Date
        if let firstEdit {
            let edit = Self.editDeadline(first: firstEdit, last: lastEdit, attempt: lastAttempt, collaborationInterval: collaborationInterval)
            deadline = failures == 0 ? min(edit, nextCheck) : max(edit, nextCheck)
        } else { deadline = nextCheck }
        let spacing = lastAttempt.addingTimeInterval(collaborationInterval)
        return max(1, max(spacing, serverRetryAt, deadline).timeIntervalSinceNow)
    }
    func retry(allowKeychainApproval: Bool = false) async {
        while connecting && enabled {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard enabled, !reviewing, Date() >= serverRetryAt else { return }
        requiresGitReview = false; issue = nil
        await flush(force: true, allowKeychainApproval: allowKeychainApproval)
        wake()
    }
    func flush() async { await flush(force: false) }
    private func flush(force: Bool, allowKeychainApproval: Bool = false, departing: Bool = false,
                       rejecting: OverleafReviewSnapshot.Change? = nil) async {
        guard enabled, visible || departing, !connecting, !Task.isCancelled,
              (!reviewing || force && !departing), let project, let library, let connection else { return }
        let wasLoading = loadingRemote
        if wasLoading {
            connecting = true
            defer { connecting = false }
            let epoch = generation
            do {
                let lease = try library.writerLease(connection)
                defer { withExtendedLifetime(lease) {} }
                let root = project.root, needsSources = project.buffers.isEmpty
                let hasUnsavedBuffers = project.dirty
                let isGitCopy = hasGitCheckout
                let (safeToPublish, recoveredDrafts, snapshot) = try await Self.background {
                    let clean = isGitCopy && ((try? OverleafGit.run(["status", "--porcelain"], at: root).data.isEmpty) == true)
                    let hasLocalEdits = try OverleafDraft.hasEntries(root)
                    // A resident unsaved buffer is newer than its disk snapshot.
                    let recoveredDrafts = try hasUnsavedBuffers ? OverleafDraft.recoveredCopies(root) : OverleafDraft.restore(root)
                    let reload = needsSources || (hasLocalEdits && !hasUnsavedBuffers)
                    let snapshot = reload ? try TeXProject.readSourceSnapshot(root) : nil
                    return (clean || hasLocalEdits, recoveredDrafts, snapshot)
                }
                try active(epoch, requiresNetwork: false)
                allowsInitialPush = safeToPublish
                recoveredDraftsDirectory = recoveredDrafts
                if let snapshot { try project.reloadReviewedFiles(snapshot: snapshot) }
                loadingRemote = false; project.overleafEditingLocked = false
                recoveryDirectory = nil
                issue = nil
            } catch is CancellationError { return }
            catch {
                issue = "Could not recover local Overleaf edits. " + error.localizedDescription
                recoveryDirectory = OverleafDraft.directory(project.root)
                nextCheck = Date().addingTimeInterval(30)
                return
            }
        }
        defer {
            if wasLoading, project.pdf == nil, visible { project.compile() }
        }
        // Local saving uses the same sleeper, independently of remote cadence.
        // Never change disk files while a Git snapshot is being prepared.
        if project.dirty, let due = localSaveDue ?? (departing ? Date.distantPast : nil) {
            guard force || Date() >= due else { return }
            guard project.save() else { localSaveDue = Date().addingTimeInterval(30); return }
            localSaveDue = nil
        }
        if !hasGitCheckout {
            if force, canConnectGit, visible, !departing {
                await connectGitIfReady(project: project, library: library, connection: connection, interactive: allowKeychainApproval)
            }
            return
        }
        guard !requiresGitReview else { return }
        guard !library.offlineMode, !NetworkAccess.offline, library.hasNetwork else {
            connected = false; reconnecting = true; pauseReason = "Offline"; return
        }
        guard library.allowsGit(connection.profileID) else {
            issue = "This local copy needs a Git connection. Add its project link with a Git token; the existing files are kept."
            pauseReason = "Git connection needed"; requiresGitReview = true; return
        }
        guard !library.busy, library.review == nil, !library.liveOwned.contains(connection.id) else { return }
        let now = Date()
        let ready = firstEdit.map { now >= Self.editDeadline(first: $0, last: lastEdit, attempt: lastAttempt, collaborationInterval: collaborationInterval) } ?? false
        let spacing = lastAttempt.addingTimeInterval(collaborationInterval)
        guard now >= serverRetryAt, force || (now >= spacing && (now >= nextCheck || (ready && failures == 0))) else { return }
        let epoch = generation
        connecting = true; syncingFiles = true
        lastAttempt = now
        var attemptedRevision = (project.editRevision, project.fileRevision)
        defer { connecting = false; syncingFiles = false }
        do {
            let lease = try library.writerLease(connection)
            library.liveOwned.insert(connection.id)
            defer { library.liveOwned.remove(connection.id); withExtendedLifetime(lease) {} }
            if allowKeychainApproval, transport == nil {
                _ = try await Self.background { try OverleafCredential.read(connection.profileID, interactive: true) }
                try active(epoch)
            }
            let root = project.root, folder = library.directory.appendingPathComponent("GitSyncRecovery")
            let transport = self.transport, allowPush = allowsInitialPush || lastConfirmedAt != nil
            try await project.refreshFileTree()
            try active(epoch)
            guard project.isComposingSource?() != true else { throw OverleafGit.SnapshotChanged() }
            guard !project.dirty || project.save() else { throw OverleafGit.Failure("Save the project before syncing.") }
            recoveryDirectory = folder
            let revision = project.editRevision, fileRevision = project.fileRevision
            attemptedRevision = (revision, fileRevision)
            gitChecks += 1
            let (attempt, transfers, preparedDrafts) = try await Self.background {
                var transfers: [OverleafGit.Transfer] = []
                var drafts: [OverleafDraft.Recovery] = []
                let attempt = Result {
                    let verifiedBase = try allowPush ? nil : OverleafGitSync.verifiedBase(connection, at: root, transport: transport)
                    return try OverleafGitSync.synchronise(connection, root: root, recovery: folder, transport: transport,
                                                          allowPush: allowPush, verifiedBase: verifiedBase, rejecting: rejecting,
                                                          recovered: { drafts.append($0) }) { transfers.append($0) }
                }
                return (attempt, transfers, drafts)
            }
            try active(epoch)
            lastGitTransfers = transfers
            let outcome = try attempt.get()
            let prepared = outcome.prepared
            if prepared.review.changes.isEmpty && !prepared.resumed {
                connected = true; reconnecting = false; issue = nil
                lastConfirmedAt = Date(); confirmedRevision = revision; confirmedFileRevision = fileRevision; library.markSynced(connection.id)
                if pendingDocumentCount == 0 { firstEdit = nil }
                scheduleAfterSync(remoteChanged: outcome.remoteChanged, installed: false)
                recoveryDirectory = nil
                return
            }
            recoveryDirectory = prepared.recovery
            let installed = try await install(prepared, in: project, epoch: epoch)
            let recovered = try await Self.background {
                try OverleafGitSync.advanceLocalBase(prepared)
                return try? OverleafDraft.recoveredCopies(root)
            }
            try active(epoch)
            if let recovered { recoveredDraftsDirectory = recovered }
            let drafts = preparedDrafts + installed.recoveredDrafts
            if !drafts.isEmpty { recoveredDrafts.send(drafts) }
            connected = true; reconnecting = false; issue = nil
            confirmedRevision = revision; lastConfirmedAt = Date(); library.markSynced(connection.id)
            if installed.matchesRemote && project.editRevision == installed.editRevision && project.fileRevision == installed.fileRevision {
                confirmedRevision = installed.editRevision; confirmedFileRevision = installed.fileRevision; firstEdit = nil
            }
            scheduleAfterSync(remoteChanged: outcome.remoteChanged, installed: true)
            try await Self.background { try OverleafSyncRecovery.finish(prepared) }
            recoveryDirectory = nil
        } catch is CancellationError { connected = false }
        catch let error where error is OverleafGit.SnapshotChanged || error is OverleafGitSync.RemoteAdvanced
            || (error as? OverleafSourceFiles.Failure) == .stale {
            guard generation == epoch else { return }
            connected = false; reconnecting = true; issue = nil; failures = 0
            nextCheck = max(Date(), lastAttempt.addingTimeInterval(collaborationInterval))
        }
        catch {
            guard generation == epoch else { return }
            connected = false; issue = error.localizedDescription
            // Merge ambiguity pauses publishing. Transient transport failures keep a bounded retry schedule.
            let sourceConflict = error is OverleafGitSync.OlderSnapshot || (error as? OverleafSource.Failure) == .conflict
            let reviewFailure = error as? OverleafGitSync.ReviewRequired
            let canRetry = sourceConflict || reviewFailure?.retryAfterEditing == true
            if canRetry, attemptedRevision != (project.editRevision, project.fileRevision) {
                issue = nil; retryConflictAfterRevision = nil
                reconnecting = true; pauseReason = "Sync delayed"; failures = 0
                nextCheck = max(Date(), lastAttempt.addingTimeInterval(collaborationInterval))
                return
            }
            retryConflictAfterRevision = canRetry ? attemptedRevision : nil
            requiresGitReview = sourceConflict || reviewFailure != nil
            reconnecting = !requiresGitReview
            pauseReason = requiresGitReview ? "Review needed" : "Sync delayed"
            failures = min(failures + 1, 6)
            let now = Date()
            if let delay = (error as? OverleafGit.Failure)?.retryAfter { serverRetryAt = max(serverRetryAt, now.addingTimeInterval(delay)) }
            nextCheck = max(serverRetryAt, now.addingTimeInterval([5.0, 15, 30, 60, 120, 180, 300][failures]))
        }
    }
    private func connectGitIfReady(project: TeXProject, library: OverleafLibrary, connection: OverleafConnection, interactive: Bool) async {
        guard !project.dirty,
              library.hasNetwork, !library.offlineMode, !NetworkAccess.offline,
              !library.busy, library.review == nil, !library.liveOwned.contains(connection.id) else { return }
        connecting = true
        defer { connecting = false }
        let epoch = generation
        let revisions = (project.editRevision, project.fileRevision)
        do {
            let updated = try await library.connectExistingCopyToGit(connection, interactive: interactive, transport: transport) {
                try active(epoch)
                guard canConnectGit, !project.dirty, revisions == (project.editRevision, project.fileRevision) else {
                    throw OverleafGit.SnapshotChanged()
                }
            }
            self.connection = updated
            hasGitCheckout = true
            allowsInitialPush = false
            gitConnectionIssue = nil
            nextCheck = .distantPast
        } catch is CancellationError { return }
        catch is OverleafGit.SnapshotChanged {
            gitConnectionIssue = "Your project changed while connecting Git. Your files are saved here. Try again when ready."
        } catch {
            gitConnectionIssue = error.localizedDescription
        }
    }
    private func install(_ prepared: OverleafGitSync.Prepared, in project: TeXProject, epoch: UUID) async throws
        -> (matchesRemote: Bool, editRevision: Int, fileRevision: Int, recoveredDrafts: [OverleafDraft.Recovery]) {
        for _ in 0..<3 {
            let root = project.root, buffers = project.buffers, saved = project.savedBuffers
            let editRevision = project.editRevision, fileRevision = project.fileRevision
            let plan = try await Self.background {
                try TeXProject.prepareLiveInstall(root: root, buffers: buffers, editRevision: editRevision, fileRevision: fileRevision,
                                                 base: prepared.review.localFiles, result: prepared.files,
                                                 head: prepared.originalHead, saved: saved)
            }
            try active(epoch)
            guard project.root == root, project.editRevision == editRevision, project.fileRevision == fileRevision else { continue }
            try project.installLiveFiles(plan)
            if plan.paths.isEmpty {
                try await project.refreshFileTree(); try active(epoch)
                return (plan.matchesRemote && project.editRevision == editRevision && project.fileRevision == fileRevision,
                        editRevision, fileRevision, plan.recoveredDrafts)
            }
            return (plan.matchesRemote, project.editRevision, project.fileRevision, plan.recoveredDrafts)
        }
        throw OverleafGit.SnapshotChanged()
    }
    private func active(_ epoch: UUID, requiresNetwork: Bool = true) throws {
        try Task.checkCancellation()
        guard enabled, epoch == generation else { throw CancellationError() }
        if requiresNetwork, NetworkAccess.offline || library?.offlineMode != false { throw CancellationError() }
    }
    private static func background<T: Sendable>(_ action: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .utility, operation: action)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
    func stop() async {
        enabled = false; generation = UUID(); ticker?.cancel(); ticker = nil; scheduledWake = nil; localSaveDue = nil
        departure?.cancel(); departure = nil
        connected = false; reconnecting = false; issue = nil
    }
    func suspend() async {
        connected = false; reconnecting = enabled
        if loadingRemote {
            // Initial draft recovery only touches the local cache.
            startTicker()
            return
        }
        ticker?.cancel(); ticker = nil; scheduledWake = nil; generation = UUID()
        if project?.dirty == true { startTicker() }
    }
    func networkChanged() async {
        if NetworkAccess.offline || library?.offlineMode == true || library?.hasNetwork == false { await suspend() }
        else if enabled {
            if failures > 0 {
                let earliest = Self.foregroundDeadline(now: Date(), attempt: lastAttempt)
                nextCheck = max(serverRetryAt, min(nextCheck, earliest))
            }
            foregrounded()
        }
    }
    func decideReviewChange(_ change: OverleafReviewSnapshot.Change, accept: Bool) async throws {
        guard enabled, connected, !connecting, !syncingFiles, !reviewing, pendingDocumentCount == 0,
              !requiresGitReview, let project, let connection, !project.compiling,
              change.singleRange, change.anchor.localPathKnown,
              project.buffers[change.anchor.file] == change.anchor.source else {
            throw OverleafGit.Failure("Wait for confirmed sync, then refresh the review.")
        }
        reviewing = true; defer { reviewing = false }
        let ranges = try await OverleafWebClient.request("/project/" + connection.projectID + "/ranges", profile: connection.profileID)
        guard try change.isCurrent(in: ranges), pendingDocumentCount == 0,
              project.buffers[change.anchor.file] == change.anchor.source else { throw OverleafGit.Failure("This change moved. Refresh the review.") }
        if !accept {
            let prepared = try OverleafReviewRejection.prepare(change, root: project.root, source: change.anchor.source)
            let after = prepared.restored
            if after != change.anchor.source {
                guard let edit = project.editSource, edit(change.anchor.file, change.anchor.source, after, "Reject Overleaf change", true) else {
                    throw OverleafGit.Failure("Open the source editor before rejecting this change.")
                }
                edited(); await flush(force: true, rejecting: change)
            }
            guard connected, issue == nil, pendingDocumentCount == 0, project.buffers[change.anchor.file] == after else {
                throw OverleafGit.Failure("The rejection is saved locally. Finish syncing before retrying.")
            }
            let service = OverleafReviewWrite(connection)
            defer { service.close() }
            try await service.open()
            let latest = try await OverleafWebClient.request("/project/" + connection.projectID + "/ranges", profile: connection.profileID)
            if try OverleafReviewRejection.needsResolution(change, ranges: latest) {
                let download = try await OverleafWebClient.request("/Project/" + connection.projectID + "/doc/" + change.documentID + "/download", profile: connection.profileID, document: true)
                let remote = try JSONSerialization.jsonObject(with: download) as? [String: Any]
                guard remote?["text"] as? String == after, pendingDocumentCount == 0,
                      project.buffers[change.anchor.file] == after else { throw OverleafGit.Failure("Source changed before completing the rejection. Refresh the review.") }
                // Overleaf's accept route removes only range metadata. The inverse source edit already went through Git.
                try await service.acceptChange(document: change.documentID, change: change.changeID)
                let confirmed = try await OverleafWebClient.request("/project/" + connection.projectID + "/ranges", profile: connection.profileID)
                guard try !OverleafReviewRejection.needsResolution(change, ranges: confirmed) else { throw OverleafGit.Failure("Source restored. Retry to finish clearing the suggestion.") }
            }
            try OverleafReviewRejection.finish(change, root: project.root)
            return
        }
        let service = OverleafReviewWrite(connection)
        defer { service.close() }
        try await service.open()
        guard pendingDocumentCount == 0, project.buffers[change.anchor.file] == change.anchor.source else { throw OverleafSource.Failure.staleDraft }
        let latest = try await OverleafWebClient.request("/project/" + connection.projectID + "/ranges", profile: connection.profileID)
        guard try change.isCurrent(in: latest), pendingDocumentCount == 0, project.buffers[change.anchor.file] == change.anchor.source else { throw OverleafGit.Failure("This change moved. Refresh the review.") }
        try await service.acceptChange(document: change.documentID, change: change.changeID)
    }
    func reviewGit() async {
        guard !loadingRemote, let project, let library, let connection else { return }
        await stop()
        await library.check(connection, save: project.save)
        enabled = true; requiresGitReview = library.review != nil
        pauseReason = "Review needed"
        if !requiresGitReview { startTicker() }
    }
}

import Combine
import SwiftUI
import WebKit
import Network

@MainActor final class OverleafLibrary: ObservableObject {
    private struct SavedProjects {
        let directory: URL
        let connections: [OverleafConnection]
    }

    private static let savedProjectsChanged = PassthroughSubject<SavedProjects, Never>()

    enum Plan: String, Codable, CaseIterable, Sendable { case free = "Free", premium = "Premium" }
    struct Account: Codable, Identifiable, Equatable, Sendable {
        let id: UUID
        var name: String
        var plan: Plan? = nil
        var premiumProjectAccess: Bool? = nil
        // Older accounts keep their existing behaviour until a plan is selected.
        var allowsGit: Bool { plan != .free || premiumProjectAccess == true }
    }
    static let premiumHint = "Git requires Overleaf Premium for you or the project owner."
    enum ProjectOpening: Equatable { case local, download, offline, unavailable }

    static func opening(hasDownload: Bool, online: Bool, allowsGit: Bool) -> ProjectOpening {
        if hasDownload { return .local }
        guard online else { return .offline }
        return allowsGit ? .download : .unavailable
    }

    enum Status { case unchecked, online, offline, changes, conflict }
    @Published private(set) var accounts: [Account] = []
    @Published private(set) var projects: [OverleafConnection] = []
    @Published private(set) var projectNameRevision = 0
    @Published private(set) var catalogue: [UUID: [OverleafWebClient.Project]] = [:]
    @Published private(set) var tags: [UUID: [OverleafWebClient.Tag]] = [:]
    @Published private(set) var unavailableTags = Set<UUID>()
    @Published var importSize = CGSize(width: 986, height: 600)
    @Published var connectionNoticePresented = false
    private var pendingConnection: (() -> Void)?
    private var proceedAfterNotice = false
    @Published var presented = false
    struct BrowserPosition {
        let profile: UUID
        let tag: String
        let query: String
        let selection: String?
    }
    var browserPosition: BrowserPosition?
    @Published var browsing = false
    @Published var busy = false
    @Published var error: String?
    @Published var review: OverleafGit.Review?
    @Published var offlineMode = false
    @Published var comments: [UUID: OverleafThreadArchive] = [:]
    var automaticPaused = Set<UUID>()
    @Published var pendingFiles = Set<UUID>()
    @Published var liveOwned = Set<UUID>()
    @Published var syncedAt: [UUID: Date] = [:]
    @Published var statuses: [UUID: Status] = [:]
    @Published var adding = false
    @Published private(set) var hasNetwork = true
    private var reachability: AnyCancellable?
    private var savedProjectsObservation: AnyCancellable?
    private var tagsNeedSave = false
    private var policyObserver: NSObjectProtocol?
    var warmProject: TeXProject?
    var warmExpiry: Task<Void, Never>?
    private var probing = false
    @Published private(set) var syncingSharedCatalogue = false
    private var sharedProfiles = Set<UUID>()
    @Published private var sharedProjects: [UUID: [OverleafWebClient.Project]] = [:]
    private var hiddenSharedProfiles: Set<UUID> {
        get { (try? JSONDecoder().decode(Set<UUID>.self, from: Data(contentsOf: directory.appendingPathComponent("hidden-shared-profiles.json")))) ?? [] }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                try? data.write(to: directory.appendingPathComponent("hidden-shared-profiles.json"), options: .atomic)
            }
        }
    }
    var syncRevision = 0
    let directory: URL
    private let connectionNoticeDefaults: UserDefaults
    private let networkAccess: NetworkAccessGate
    init(directory: URL? = nil, connectionNoticeDefaults: UserDefaults = .standard, networkAccess: NetworkAccessGate = NetworkAccess.gate) {
        self.connectionNoticeDefaults = connectionNoticeDefaults
        self.networkAccess = networkAccess
        self.directory = directory ?? Self.defaultDirectory
        do { try OverleafAccountEdit.recover(under: self.directory) } catch { self.error = error.localizedDescription }
        if let data = try? Data(contentsOf: self.directory.appendingPathComponent("projects.json")), let saved = try? JSONDecoder().decode([OverleafConnection].self, from: data) { projects = saved }
        if let data = try? Data(contentsOf: self.directory.appendingPathComponent("accounts.json")), let saved = try? JSONDecoder().decode([Account].self, from: data) { accounts = saved }
        if let data = try? Data(contentsOf: self.directory.appendingPathComponent("project-tags.json")), let saved = try? JSONDecoder().decode([UUID: [OverleafWebClient.Tag]].self, from: data) { tags = saved }
        for project in projects where !accounts.contains(where: { $0.id == project.profileID }) { accounts.append(Account(id: project.profileID, name: project.account)) }
        if let data = try? Data(contentsOf: catalogueFile), let saved = try? JSONDecoder().decode([UUID: [OverleafWebClient.Project]].self, from: data) {
            catalogue = saved.filter { entry in accounts.contains { $0.id == entry.key } }
            // A shutdown between moving the copy to Trash and updating the index leaves a cloud card.
            projects = projects.filter { project in
                let known = catalogue[project.profileID]?.contains { $0.id == project.projectID && $0.downloadID == project.id } == true
                return !known || FileManager.default.fileExists(atPath: root(project).path)
            }
        }
        for project in projects { if let date = UserDefaults.standard.object(forKey: "overleaf.synced." + project.id.uuidString) as? Date { syncedAt[project.id] = date } }
        let libraryDirectory = self.directory.standardizedFileURL
        savedProjectsObservation = Self.savedProjectsChanged.sink { [weak self] change in
            guard let self, change.directory == libraryDirectory, self.projects != change.connections else { return }
            self.projects = change.connections
        }
        policyObserver = NotificationCenter.default.addObserver(forName: NetworkAccessGate.changed, object: networkAccess, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.networkAccess.offline {
                    if self.browsing && !self.hasLocalProjects { self.browsing = false }
                    if self.presented { self.presented = false }
                }
                self.objectWillChange.send()
            }
        }
    }
    deinit { if let policyObserver { NotificationCenter.default.removeObserver(policyObserver) } }

    func projectsForLibrary(_ id: UUID) -> [OverleafWebClient.Project] {
        catalogue[id] ?? sharedProjects[id] ?? []
    }

    func syncSharedCatalogue() async {
        guard directory == Self.defaultDirectory, !syncingSharedCatalogue,
              UserDefaults.standard.string(forKey: StorageLocation.preference) != nil,
              let root = StoragePaths.commonFolder(storage: StorageLocation.root(), reference: StoragePaths.reference()) else { return }
        syncingSharedCatalogue = true
        defer { syncingSharedCatalogue = false }
        let folder = root.appendingPathComponent("Overleaf Library", isDirectory: true)
        let machine = StorageLocation.machineID()
        let local = accounts.filter { !sharedProfiles.contains($0.id) }
        let localProjects = Dictionary(grouping: projects, by: \.profileID)
        let catalogueDate = try? catalogueFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let portable = local.map { account in
            let downloaded = (localProjects[account.id] ?? []).map { project in
                OverleafWebClient.Project(id: project.projectID, name: project.name, tags: tags[project.id] ?? [], tagsLoaded: tags[project.id] != nil)
            }
            let listed = catalogue[account.id] ?? []
            let ids = Set(listed.map(\.id))
            let portableProjects = SharedOverleafCatalogue.portableProjects(listed + downloaded.filter { !ids.contains($0.id) })
            return SharedOverleafCatalogue.Profile(account: account, projects: portableProjects,
                                                    catalogueUpdated: catalogue[account.id] == nil ? nil : catalogueDate)
        }
        guard let peers = try? await Task.detached(priority: .utility, operation: {
            try StorageLocation.requireAvailable()
            return try SharedOverleafCatalogue.exchange(portable, in: folder, machine: machine)
        }).value, !Task.isCancelled else { return }

        let hidden = hiddenSharedProfiles
        var available = accounts.filter { !sharedProfiles.contains($0.id) }
        var imported = Set<UUID>()
        var hints: [UUID: [OverleafWebClient.Project]] = [:]
        for profile in peers where !hidden.contains(profile.account.id) {
            let account = profile.account
            guard !account.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !available.contains(where: { $0.id != account.id && $0.name.localizedCaseInsensitiveCompare(account.name) == .orderedSame }) else { continue }
            if !available.contains(where: { $0.id == account.id }) {
                available.append(account)
                imported.insert(account.id)
            }
            hints[account.id] = SharedOverleafCatalogue.portableProjects(profile.projects)
        }
        sharedProfiles = imported
        if accounts != available { accounts = available }
        if sharedProjects != hints { sharedProjects = hints }
    }

    func watchReachability() {
        guard reachability == nil else { return }
        reachability = Self.networkStatus.removeDuplicates().sink { [weak self] available in
            MainActor.assumeIsolated {
                if let self, self.hasNetwork != available { self.hasNetwork = available }
            }
        }
    }

    private static let networkStatus: CurrentValueSubject<Bool, Never> = {
        let status = CurrentValueSubject<Bool, Never>(true)
        network.pathUpdateHandler = { path in
            let available = path.status == .satisfied
            DispatchQueue.main.async { status.send(available) }
        }
        network.start(queue: DispatchQueue(label: "local.remile.overleaf.reachability"))
        return status
    }()
    private static let network = NWPathMonitor()

    nonisolated static func clearAbandonedManualReviews() {
        try? FileManager.default.removeItem(at: defaultDirectory.appendingPathComponent("Reviews"))
    }
    static func syncAge(_ date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        return minutes == 0 ? "Synced just now" : "Synced \(minutes) min ago"
    }
    func renameProject(_ id: UUID, to name: String) async throws {
        guard let project = projects.first(where: { $0.id == id }) else { throw OverleafProjectRename.Failure.unavailable }
        try await renameProject(project.projectID, profile: project.profileID, to: name)
    }

    func renameProject(_ projectID: String, profile: UUID, to name: String, remotely: (String, UUID, String) async throws -> Void = {
        try await OverleafReviewWrite.renameProject($0, profile: $1, name: $2)
    }) async throws {
        _ = try OverleafProjectRename.path(projectID: projectID, name: name)
        guard !busy, accounts.contains(where: { $0.id == profile }),
              projects.contains(where: { $0.profileID == profile && $0.projectID == projectID })
                || catalogue[profile]?.contains(where: { $0.id == projectID }) == true else {
            throw OverleafProjectRename.Failure.unavailable
        }
        try NetworkAccess.requireOnline()
        guard !offlineMode else { throw NetworkAccessGate.Offline() }
        guard hasNetwork else { throw OverleafProjectRename.Failure.offline }
        busy = true
        defer { busy = false }
        try await remotely(projectID, profile, name)

        var updatedProjects = projects
        let localRename = updatedProjects.firstIndex { $0.profileID == profile && $0.projectID == projectID && $0.name != name }
        if let localRename { updatedProjects[localRename].name = name }
        var updatedCatalogue = catalogue
        if let index = updatedCatalogue[profile]?.firstIndex(where: { $0.id == projectID }) {
            updatedCatalogue[profile]?[index].name = name
            updatedCatalogue[profile]?[index].localName = nil
        }
        defer { projectNameRevision += 1 }
        do {
            if localRename != nil { try persist(updatedProjects) }
            try storeCatalogue(updatedCatalogue)
        } catch {
            projects = updatedProjects
            catalogue = updatedCatalogue
            self.error = "Overleaf renamed the project, but remile could not save the name on this Mac. " + error.localizedDescription
        }
    }
    func setProjectTrashed(_ projectID: String, profile: UUID, trashed: Bool,
                           remotely: (String, UUID, Bool) async throws -> Void = {
        try await OverleafReviewWrite.setProjectTrashed($0, profile: $1, trashed: $2)
    }) async throws {
        _ = try OverleafReviewWrite.projectTrashRoute(projectID, trashed: trashed)
        guard !busy, accounts.contains(where: { $0.id == profile }) else { throw OverleafWebClient.Failure.unavailable }
        let cached = projectsForLibrary(profile).first { $0.id == projectID }
        let local = projects.first { $0.profileID == profile && $0.projectID == projectID }
        guard let project = cached ?? local.map({
            OverleafWebClient.Project(id: $0.projectID, name: $0.name, tags: tags[$0.id] ?? [],
                                      tagsLoaded: tags[$0.id] != nil, downloadID: $0.id)
        }) else { throw OverleafWebClient.Failure.unavailable }
        try NetworkAccess.requireOnline()
        guard !offlineMode else { throw NetworkAccessGate.Offline() }
        guard hasNetwork else { throw OverleafWebClient.Failure.unavailable }
        guard (project.trashed == true) != trashed else { return }
        busy = true
        defer { busy = false }
        try await remotely(projectID, profile, trashed)

        // Keep the catalogue identity so Undo can reunite an existing download with the cloud entry.
        var updated = catalogue
        var entries = projectsForLibrary(profile)
        if let index = entries.firstIndex(where: { $0.id == projectID }) {
            entries[index].trashed = trashed ? true : nil
            entries[index].downloadID = entries[index].downloadID ?? local?.id
        } else {
            var entry = project
            entry.trashed = trashed ? true : nil
            entries.append(entry)
        }
        updated[profile] = entries
        do { try storeCatalogue(updated) }
        catch {
            catalogue = updated
            self.error = "Overleaf confirmed the change. remile could not update the saved list on this Mac."
        }
    }

    func title(for root: URL) -> String {
        connection(for: root) == nil ? "LaTeX" : "Overleaf"
    }
    func probe(_ project: OverleafConnection) async {
        watchReachability()
        guard allowsGit(project), !busy, !probing, !offlineMode, !NetworkAccess.offline, hasNetwork else { return }; probing = true; defer { probing = false }
        let root = root(project), revision = syncRevision
        do {
            let state = try await Task.detached {
                let remote = try OverleafGit.run(["ls-remote", "--exit-code", project.remote, "refs/heads/" + project.branch], at: root, credential: project.profileID).text.split(whereSeparator: \.isWhitespace).first.map(String.init)
                let local = try OverleafGit.run(["rev-parse", "HEAD"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let remote else { throw OverleafGit.Failure("Project revision unavailable.") }
                return (remote != local, try !OverleafGit.run(["status", "--porcelain", "--untracked-files=normal"], at: root).data.isEmpty)
            }.value
            if revision == syncRevision, projects.contains(where: { $0.id == project.id }) {
                if state.0 || state.1 { if statuses[project.id] != .conflict { statuses[project.id] = .changes } }
                else { statuses[project.id] = .online }
            }
        } catch { if revision == syncRevision { statuses[project.id] = .offline } }
    }
    nonisolated static var defaultDirectory: URL {
        EditorBridge.directory.deletingLastPathComponent().appendingPathComponent("Overleaf", isDirectory: true)
    }
    nonisolated static func projectRoot(_ project: OverleafConnection, directory: URL) -> URL {
        directory.appendingPathComponent("Projects/" + project.id.uuidString, isDirectory: true)
    }
    func root(_ project: OverleafConnection) -> URL { Self.projectRoot(project, directory: directory) }
    func hasLocalCopy(_ project: OverleafConnection) -> Bool {
        (try? root(project).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
    private var hasLocalProjects: Bool { projects.contains(where: hasLocalCopy) }
    func connection(for root: URL) -> OverleafConnection? { projects.first { self.root($0).standardizedFileURL.path == root.standardizedFileURL.path } }
    func isManagedProjectRoot(_ url: URL) -> Bool {
        let root = url.standardizedFileURL
        let projectsDirectory = directory.standardizedFileURL.appendingPathComponent("Projects", isDirectory: true)
        return root.deletingLastPathComponent().path == projectsDirectory.path && UUID(uuidString: root.lastPathComponent) != nil
    }

    func showsInRecent(_ url: URL) -> Bool {
        !isManagedProjectRoot(url) || connection(for: url) != nil
    }

    func savedAccount(_ label: String) -> OverleafConnection? { projects.first { $0.account == label.trimmingCharacters(in: .whitespacesAndNewlines) } }
    func account(_ label: String) -> Account? { accounts.first { $0.name == label.trimmingCharacters(in: .whitespacesAndNewlines) } }
    func requestConnection(allowOffline: Bool = false, _ action: @escaping () -> Void) {
        guard allowOffline || (!networkAccess.offline && !offlineMode) else {
            error = "Connect to the internet to open Overleaf."
            return
        }
        guard OverleafConnectionNotice.accepted(in: connectionNoticeDefaults) else {
            pendingConnection = { [weak self] in self?.requestConnection(allowOffline: allowOffline, action) }
            proceedAfterNotice = false
            connectionNoticePresented = true
            return
        }
        action()
    }
    func respondToConnectionNotice(agree: Bool) {
        if agree { connectionNoticeDefaults.set(OverleafConnectionNotice.version, forKey: OverleafConnectionNotice.key) }
        proceedAfterNotice = agree
        connectionNoticePresented = false
    }
    func finishConnectionNotice() {
        let action = proceedAfterNotice ? pendingConnection : nil
        pendingConnection = nil
        proceedAfterNotice = false
        action?()
    }
    func openLibrary(add: Bool = false, from window: NSWindow? = nil) {
        requestConnection(allowOffline: !add && hasLocalProjects) { [weak self] in
            self?.showLibrary(add: add, from: window)
        }
    }
    private func showLibrary(add: Bool, from window: NSWindow?) {
        if add, let window = window ?? NSApp.keyWindow ?? NSApp.mainWindow {
            let parent = window.sheetParent ?? window
            importSize = OverleafImportSizing.fit(parent: parent.contentLayoutRect.size, screen: parent.screen?.visibleFrame.size ?? parent.frame.size)
        }
        adding = add; if add { presented = true } else { presented = false; browsing = true }; error = nil }
    @discardableResult func moveProject(_ id: UUID, before target: UUID?) -> Bool {
        moveProjects([id], before: target)
    }
    @discardableResult func moveProjects(_ ids: Set<UUID>, before target: UUID?) -> Bool {
        let moving = projects.filter { ids.contains($0.id) }
        guard !moving.isEmpty, moving.count == ids.count,
              target.map({ id in !ids.contains(id) && projects.contains(where: { $0.id == id }) }) ?? true else { return false }
        var updated = projects.filter { !ids.contains($0.id) }
        let index = target.flatMap { target in updated.firstIndex { $0.id == target } } ?? updated.count
        updated.insert(contentsOf: moving, at: index)
        do { try persist(updated); return true } catch { self.error = error.localizedDescription; return false }
    }
    func isFreeLimited(_ project: OverleafConnection) -> Bool {
        accounts.first { $0.id == project.profileID }.map { $0.plan == .free && !$0.allowsGit } ?? false
    }
    func allowsGit(_ project: OverleafConnection) -> Bool { allowsGit(project.profileID) && OverleafGit.hasCheckout(root(project)) }
    func allowsGit(_ profile: UUID) -> Bool { accounts.first { $0.id == profile }?.allowsGit ?? true }
    func setPlan(_ plan: Plan, premiumProjectAccess: Bool, for id: UUID) {
        guard !busy, var account = accounts.first(where: { $0.id == id }) else { return }
        account.plan = plan; account.premiumProjectAccess = premiumProjectAccess
        do {
            let updated = accounts.map { $0.id == id ? account : $0 }
            let persisted = updated.filter { $0.id == id || !sharedProfiles.contains($0.id) }
            try JSONEncoder().encode(persisted).write(to: directory.appendingPathComponent("accounts.json"), options: .atomic)
            sharedProfiles.remove(id)
            accounts = updated; error = nil
        } catch { self.error = error.localizedDescription }
    }
    @discardableResult func saveAccount(name: String, token: String, plan: Plan? = nil, premiumProjectAccess: Bool? = nil) -> Account? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines), token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { error = "Name this account."; return nil }
        var account = account(name) ?? Account(id: UUID(), name: name)
        if let plan { account.plan = plan }
        if let premiumProjectAccess { account.premiumProjectAccess = premiumProjectAccess }
        do {
            if !token.isEmpty { try OverleafCredential.store(token, id: account.id) }
            var updated = accounts.filter { $0.id != account.id }; updated.append(account)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let persisted = updated.filter { $0.id == account.id || !sharedProfiles.contains($0.id) }
            try JSONEncoder().encode(persisted).write(to: directory.appendingPathComponent("accounts.json"), options: .atomic)
            sharedProfiles.remove(account.id)
            accounts = updated; error = nil; return account
        } catch { self.error = error.localizedDescription; return nil }
    }
    @discardableResult func renameAccount(_ id: UUID, to value: String) -> Bool {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, let index = accounts.firstIndex(where: { $0.id == id }) else { return false }
        guard !name.isEmpty else { error = "Name this account."; return false }
        guard !accounts.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { error = "An account already uses this name."; return false }
        var updatedAccounts = accounts; updatedAccounts[index].name = name
        let persisted = updatedAccounts.filter { $0.id == id || !sharedProfiles.contains($0.id) }
        let updatedProjects = projects.map { project -> OverleafConnection in
            var value = project; if value.profileID == id { value.account = name }; return value
        }
        do {
            try OverleafAccountEdit.apply(.init(accounts: JSONEncoder().encode(persisted), projects: JSONEncoder().encode(updatedProjects), removedProjects: [], removedProfile: nil), under: directory)
            sharedProfiles.remove(id)
            accounts = updatedAccounts
            publishSavedProjects(updatedProjects)
            error = nil
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func removeAccount(_ id: UUID, prepare: (URL) -> Bool) async -> Bool {
        guard !busy, accounts.contains(where: { $0.id == id }) else { return false }
        let owned = projects.filter { $0.profileID == id }
        if let warmProject, owned.contains(where: { root($0).path == warmProject.root.path }) { await discardWarmProject() }
        guard !owned.contains(where: { liveOwned.contains($0.id) }) else { error = "Close this account's open projects before removing it."; return false }
        guard owned.allSatisfy({ prepare(root($0)) }) else { return false }
        busy = true; defer { busy = false }; error = nil
        do {
            let leases = try owned.map { try writerLease($0) }
            defer { withExtendedLifetime(leases) {} }
            let updatedAccounts = accounts.filter { $0.id != id }, updatedProjects = projects.filter { $0.profileID != id }
            let persisted = updatedAccounts.filter { !sharedProfiles.contains($0.id) }
            let change = OverleafAccountEdit.Change(accounts: try JSONEncoder().encode(persisted), projects: try JSONEncoder().encode(updatedProjects), removedProjects: owned, removedProfile: id)
            try await OverleafWebIdentity.forget(id)
            try OverleafCredential.erase(id)
            let folder = directory
            try await Task.detached { try OverleafAccountEdit.apply(change, under: folder) }.value
            hiddenSharedProfiles.insert(id)
            sharedProfiles.remove(id)
            accounts = updatedAccounts
            publishSavedProjects(updatedProjects)
            if catalogue[id] != nil {
                var updated = catalogue
                updated[id] = nil
                if (try? storeCatalogue(updated)) == nil { catalogue = updated }
            }
            for project in owned {
                tags[project.id] = nil; comments[project.id] = nil; statuses[project.id] = nil; syncedAt[project.id] = nil
                automaticPaused.remove(project.id); pendingFiles.remove(project.id); unavailableTags.remove(project.id)
                UserDefaults.standard.removeObject(forKey: "overleaf.synced." + project.id.uuidString)
            }
            if let data = try? JSONEncoder().encode(tags) { try? data.write(to: directory.appendingPathComponent("project-tags.json"), options: .atomic) }
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    private func storedProjects() throws -> [OverleafConnection] {
        let file = directory.appendingPathComponent("projects.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return projects }
        return try JSONDecoder().decode([OverleafConnection].self, from: Data(contentsOf: file))
    }

    private func persist(_ updated: [OverleafConnection]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(updated).write(to: directory.appendingPathComponent("projects.json"), options: .atomic)
        publishSavedProjects(updated)
    }

    private func publishSavedProjects(_ updated: [OverleafConnection]) {
        if projects != updated { projects = updated }
        Self.savedProjectsChanged.send(.init(directory: directory.standardizedFileURL, connections: updated))
    }

    func connectExistingCopyToGit(_ connection: OverleafConnection, interactive: Bool, transport: String?,
                                  validate: () throws -> Void) async throws -> OverleafConnection {
        guard allowsGit(connection.profileID),
              !busy, review == nil, !liveOwned.contains(connection.id) else {
            throw OverleafGit.Failure("Git sync is unavailable for this project right now.")
        }
        let writer = try writerLease(connection)
        liveOwned.insert(connection.id)
        let root = root(connection)
        let stage = root.deletingLastPathComponent().appendingPathComponent(".git-connect-" + UUID().uuidString)
        defer {
            liveOwned.remove(connection.id)
            try? FileManager.default.removeItem(at: stage)
            withExtendedLifetime(writer) {}
        }
        let prepare = Task.detached(priority: .utility) {
            if transport == nil { _ = try OverleafCredential.read(connection.profileID, interactive: interactive) }
            let branch = try OverleafGit.clone(connection, root: stage, transport: transport)
            try OverleafGit.verifyLocalSource(root: root, clone: stage)
            return branch
        }
        let branch = try await withTaskCancellationHandler { try await prepare.value } onCancel: { prepare.cancel() }
        try validate()
        var stored = try storedProjects()
        guard let index = stored.firstIndex(where: { $0 == connection }) else {
            throw OverleafGit.SnapshotChanged()
        }
        stored[index].branch = branch
        try OverleafGit.installGitMetadata(root: root, clone: stage, remote: transport ?? connection.remote) {
            try persist(stored)
        }
        return stored[index]
    }

    func connectLive(projectID: String, profile: UUID,
                     download: (OverleafConnection, URL) async throws -> Void = { project, output in
                         try await OverleafWebIdentity.restore(project.profileID)
                         try await OverleafLiveDownload(project: project, output: output).fetch()
                     }) async -> OverleafConnection? {
        guard !busy, !offlineMode, hasNetwork, !NetworkAccess.offline else { return nil }
        guard let id = OverleafProjectID.parse(projectID),
              let account = accounts.first(where: { $0.id == profile }),
              let listed = projectsForLibrary(profile).first(where: { $0.id == id && $0.trashed != true }) else {
            error = "Refresh your Overleaf projects and open this project from the list."
            return nil
        }
        busy = true; error = nil
        defer { busy = false }
        do {
            let stored = try storedProjects()
            let existing = stored.first { $0.profileID == profile && $0.projectID == id }
            let project = existing ?? OverleafConnection(id: listed.downloadID ?? UUID(), profileID: profile, projectID: id,
                                                          name: listed.name, account: account.name, branch: "master")
            let lease = try writerLease(project)
            defer { withExtendedLifetime(lease) {} }
            if let existing, hasLocalCopy(existing) {
                publishSavedProjects(stored)
                return existing
            }

            let root = root(project)
            let manager = FileManager.default
            let stage = root.deletingLastPathComponent().appendingPathComponent(".remile-live-" + UUID().uuidString)
            try manager.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: stage) }
            let archive = stage.appendingPathComponent("source.zip")
            try await download(project, archive)
            let extracted = stage.appendingPathComponent("source")
            let prepare = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                let size = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
                guard size <= OverleafLiveDownload.maximumBytes else { throw OverleafSourceFiles.Failure.invalid }
                try TeXSourceArchive.extract(Data(contentsOf: archive, options: .mappedIfSafe), at: extracted)
                return try TeXSourceArchive.projectRoot(in: extracted)
            }
            let source = try await withTaskCancellationHandler { try await prepare.value } onCancel: { prepare.cancel() }
            try Task.checkCancellation()
            guard !offlineMode, !NetworkAccess.offline else { throw NetworkAccessGate.Offline() }
            try manager.moveItem(at: source, to: root)
            do { try persist(try storedProjects().filter { $0.id != project.id } + [project]) }
            catch {
                try? manager.moveItem(at: root, to: stage.appendingPathComponent("unused-source"))
                throw error
            }
            return project
        } catch {
            if !(error is CancellationError) { self.error = error.localizedDescription }
            return nil
        }
    }

    func connect(url: String, name: String, profile: UUID, token: String = "") async -> OverleafConnection? {
        guard !busy else { return nil }
        guard let account = accounts.first(where: { $0.id == profile }) else {
            error = "This account is no longer available."
            return nil
        }
        guard let projectID = OverleafConnection.projectID(url) else {
            error = "Enter an Overleaf project link."
            return nil
        }
        guard account.allowsGit else {
            error = Self.premiumHint
            return nil
        }
        busy = true
        error = nil
        defer { busy = false }
        let savedID = catalogue[profile]?.first { $0.id == projectID }?.downloadID
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var project = OverleafConnection(id: savedID ?? UUID(), profileID: profile, projectID: projectID,
                                         name: title.isEmpty ? "Overleaf project" : title, account: account.name, branch: "master")
        let root = root(project)
        do {
            if !token.isEmpty, saveAccount(name: account.name, token: token) == nil { return nil }
            let writer = try writerLease(project)
            defer { withExtendedLifetime(writer) {} }
            let stored = try storedProjects()
            if let alreadyDownloaded = stored.first(where: {
                $0.profileID == project.profileID && $0.projectID == projectID && OverleafGit.hasCheckout(self.root($0))
            }) {
                publishSavedProjects(stored)
                return alreadyDownloaded
            }
            guard !FileManager.default.fileExists(atPath: root.path) else {
                throw OverleafGit.Failure("A local copy already exists. Reveal it in Finder before downloading another copy.")
            }
            let connection = project
            do {
                project.branch = try await Task.detached(priority: .userInitiated) {
                    _ = try OverleafCredential.read(connection.profileID, interactive: true)
                    return try OverleafGit.clone(connection, root: root)
                }.value
                try persist(try storedProjects().filter { $0.id != project.id } + [project])
                statuses[project.id] = .online
                return project
            } catch {
                if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.trashItem(at: root, resultingItemURL: nil) }
                throw error
            }
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }
    private var catalogueFile: URL { directory.appendingPathComponent("project-catalogue.json") }

    private func storeCatalogue(_ updated: [UUID: [OverleafWebClient.Project]]) throws {
        guard updated != catalogue else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(updated).write(to: catalogueFile, options: .atomic)
        catalogue = updated
    }

    func rememberCatalogue(_ listed: [OverleafWebClient.Project], profile: UUID) throws {
        guard accounts.contains(where: { $0.id == profile }) else { return }
        if sharedProfiles.contains(profile) {
            let persisted = accounts.filter { $0.id == profile || !sharedProfiles.contains($0.id) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(persisted).write(to: directory.appendingPathComponent("accounts.json"), options: .atomic)
            sharedProfiles.remove(profile)
        }
        let previous = catalogue[profile] ?? sharedProjects[profile] ?? []
        let savedIDs = Dictionary(previous.compactMap { item in item.downloadID.map { (item.id, $0) } },
                                  uniquingKeysWith: { first, _ in first })
        let localNames = Dictionary(previous.compactMap { item in item.localName.map { (item.id, $0) } },
                                    uniquingKeysWith: { first, _ in first })
        var updated = catalogue
        let visible = OverleafProjects.retainingTags(listed, previous: previous).map { item in
            var item = item
            item.downloadID = savedIDs[item.id]
            item.localName = localNames[item.id]
            return item
        }
        // The dashboard catalogue omits trashed projects. A returned project clears its marker.
        let listedIDs = Set(listed.map(\.id))
        updated[profile] = visible + previous.filter { $0.trashed == true && !listedIDs.contains($0.id) }
        try storeCatalogue(updated)
        rememberTags(listed, profile: profile)
    }

    func localCopyIssue(_ project: OverleafConnection, hasCheckout: Bool, isOpen: (URL) -> Bool) -> String? {
        if isOpen(root(project)) { return "Close this project before freeing space." }
        if review?.connection.id == project.id || pendingFiles.contains(project.id) || liveOwned.contains(project.id) {
            return "Finish syncing before freeing space."
        }
        if hasCheckout && (offlineMode || NetworkAccess.offline || !hasNetwork) {
            return "Connect to Overleaf to check this Git copy."
        }
        return nil
    }

    func freeSpace(_ selected: [OverleafConnection], allowUnverified: Set<UUID> = [],
                   isOpen: (URL) -> Bool, didRemove: (URL) -> Void,
                   moveToTrash: (URL) throws -> URL? = { path in
                       var trashed: NSURL?
                       try FileManager.default.trashItem(at: path, resultingItemURL: &trashed)
                       return trashed as URL?
                   },
                   checking: (OverleafConnection) -> Void) async -> [UUID: String] {
        guard !busy else {
            return Dictionary(selected.map { ($0.id, "Wait for the current operation and try again.") },
                              uniquingKeysWith: { first, _ in first })
        }
        busy = true
        error = nil
        defer { busy = false }
        var failures: [UUID: String] = [:]
        var checked = Set<UUID>()
        for project in selected where checked.insert(project.id).inserted {
            checking(project)
            do {
                try await trashLocalCopy(project, allowUnverified: allowUnverified.contains(project.id),
                                         isOpen: isOpen, didRemove: didRemove, moveToTrash: moveToTrash)
            }
            catch { failures[project.id] = error.localizedDescription }
        }
        return failures
    }

    private func trashLocalCopy(_ project: OverleafConnection, allowUnverified: Bool, isOpen: (URL) -> Bool,
                                didRemove: (URL) -> Void, moveToTrash: (URL) throws -> URL?) async throws {
        let path = root(project)
        let hasCheckout = OverleafGit.hasCheckout(path)
        if let issue = localCopyIssue(project, hasCheckout: hasCheckout, isOpen: isOpen) { throw OverleafGit.Failure(issue) }
        guard projects.contains(project), hasLocalCopy(project) else {
            throw OverleafGit.Failure("The local copy is no longer in this library.")
        }
        guard hasCheckout || allowUnverified else {
            throw OverleafGit.Failure("Sync is unverified. Review this copy before moving it to Trash.")
        }
        if warmProject?.root.path == path.path { await discardWarmProject() }
        let writer = try writerLease(project)
        defer { withExtendedLifetime(writer) {} }
        if hasCheckout {
            let recovery = directory.appendingPathComponent("GitSyncRecovery")
            let verify = Task.detached(priority: .utility) {
                try OverleafGit.verifyRemovableCopy(project, root: path, recovery: recovery)
            }
            try await withTaskCancellationHandler { try await verify.value } onCancel: { verify.cancel() }
        }
        try Task.checkCancellation()
        guard OverleafGit.hasCheckout(path) == hasCheckout else {
            throw OverleafGit.Failure("The project's Git connection changed. Review the local copy and try again.")
        }
        if let issue = localCopyIssue(project, hasCheckout: hasCheckout, isOpen: isOpen) { throw OverleafGit.Failure(issue) }
        let current = try storedProjects()
        guard current.contains(project) else { throw OverleafGit.Failure("The project changed. Reopen the library and try again.") }
        var updated = catalogue
        var listed = updated[project.profileID] ?? []
        if let index = listed.firstIndex(where: { $0.id == project.projectID }) {
            listed[index].downloadID = project.id
        } else {
            listed.append(.init(id: project.projectID, name: project.name, tags: tags[project.id] ?? [],
                                tagsLoaded: tags[project.id] != nil, downloadID: project.id))
        }
        updated[project.profileID] = listed
        try storeCatalogue(updated)
        let trashed = try moveToTrash(path)
        do { try persist(current.filter { $0.id != project.id }) }
        catch {
            if let trashed { try FileManager.default.moveItem(at: trashed, to: path) }
            throw error
        }
        didRemove(path)
        statuses.removeValue(forKey: project.id)
        comments.removeValue(forKey: project.id)
        syncedAt.removeValue(forKey: project.id)
        automaticPaused.remove(project.id)
        UserDefaults.standard.removeObject(forKey: "overleaf.synced." + project.id.uuidString)
        if hasCheckout {
            let directory = directory
            do {
                try await Task.detached(priority: .utility) {
                    try OverleafSourceArchive.removeLegacyCopies(project.id, under: directory)
                }.value
            } catch { self.error = "Moved to Trash. A cached file could not be removed." }
        }
    }

    func rememberTags(_ catalog: [OverleafWebClient.Project], profile: UUID) {
        let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var updatedTags = tags
        var updatedUnavailable = unavailableTags
        for project in projects where project.profileID == profile {
            if let item = byID[project.projectID] {
                if item.tagsLoaded {
                    updatedTags[project.id] = item.tags
                    updatedUnavailable.remove(project.id)
                } else {
                    updatedUnavailable.insert(project.id)
                }
            }
        }
        if updatedUnavailable != unavailableTags { unavailableTags = updatedUnavailable }
        if updatedTags != tags { tags = updatedTags; tagsNeedSave = true }
        guard tagsNeedSave else { return }
        do {
            let data = try JSONEncoder().encode(updatedTags)
            try data.write(to: directory.appendingPathComponent("project-tags.json"), options: .atomic)
            tagsNeedSave = false
        } catch {
            // Keep the labels usable and retry persistence on the next catalogue load.
        }
    }
    func check(_ project: OverleafConnection, save: () -> Bool = { true }) async {
        watchReachability()
        guard allowsGit(project) else { error = Self.premiumHint; return }
        guard !busy, !liveOwned.contains(project.id), !offlineMode, !NetworkAccess.offline, hasNetwork else { return }
        busy = true; syncRevision += 1; error = nil
        let root = root(project), reviews = directory.appendingPathComponent("Reviews")
        do {
            let writer = try writerLease(project); defer { withExtendedLifetime(writer) {} }
            guard save() else { busy = false; return }
            let recovery = directory.appendingPathComponent("GitSyncRecovery")
            let prepared = try await Task.detached {
                try Self.prepareComparison(project, root: root, reviews: reviews, recovery: recovery)
            }.value
            pendingFiles.remove(project.id)
            if prepared.changes.isEmpty {
                markSynced(project.id)
            } else { review = prepared; statuses[project.id] = prepared.changes.contains(where: \.conflict) ? .conflict : .changes }
        }
        catch { statuses[project.id] = .offline; self.error = error.localizedDescription }
        busy = false
    }
    private nonisolated static func prepareComparison(_ connection: OverleafConnection, root: URL, reviews: URL,
                                                      recovery: URL, transport: String? = nil) throws -> OverleafGit.Review {
        let comparison = try OverleafGit.prepare(connection, root: root, reviewRoot: reviews, transport: transport)
        if comparison.changes.isEmpty {
            defer { try? FileManager.default.removeItem(at: comparison.stage) }
            try OverleafGitSync.finishMatchingReview(comparison, recovery: recovery)
        }
        return comparison
    }

    func dismissReview() {
        if let stage = review?.stage { try? FileManager.default.removeItem(at: stage) }
        review = nil
    }
    func applyVersion(_ version: OverleafGit.ReviewVersion, path: String, reload: (URL) -> Void) async {
        guard let review, !busy, !liveOwned.contains(review.connection.id), !offlineMode else { return }
        guard allowsGit(review.connection) else { error = Self.premiumHint; return }
        busy = true; syncRevision += 1; error = nil
        defer { busy = false }
        var applied = false
        do {
            let writer = try writerLease(review.connection)
            defer { withExtendedLifetime(writer) {} }
            try await Task.detached { try OverleafGit.applyVersion(version, path: path, in: review) }.value
            applied = true
            if version == .overleaf { reload(review.root) }
            let reviews = review.stage.deletingLastPathComponent()
            let recovery = directory.appendingPathComponent("GitSyncRecovery")
            let updated = try await Task.detached {
                try Self.prepareComparison(review.connection, root: review.root, reviews: reviews, recovery: recovery, transport: review.transport)
            }.value
            try? FileManager.default.removeItem(at: review.stage)
            if updated.changes.isEmpty {
                self.review = nil
                markSynced(review.connection.id)
            } else {
                self.review = updated
                statuses[review.connection.id] = updated.changes.contains(where: \.conflict) ? .conflict : .changes
            }
        } catch {
            if applied {
                self.error = "The file was updated. Check again to refresh the comparison."
            } else {
                self.error = error.localizedDescription
            }
            dismissReview()
        }
    }

    func finish(choices: [String: Bool], publish: Bool, reload: @escaping (URL) -> Void) async {
        guard let review, !busy, !liveOwned.contains(review.connection.id), !offlineMode else { return }
        guard allowsGit(review.connection) else { error = Self.premiumHint; return }
        busy = true; syncRevision += 1; error = nil
        do {
            let writer = try writerLease(review.connection); defer { withExtendedLifetime(writer) {} }
            let recovery = directory.appendingPathComponent("GitSyncRecovery")
            try await Task.detached {
                try OverleafGit.finish(review, choices: choices, publish: publish)
                try OverleafSyncRecovery.finishReviewed(review.connection, root: review.root, recovery: recovery)
            }.value
            let root = review.root; dismissReview(); reload(root)
            if publish || !review.localChanges { markSynced(review.connection.id) }
            else { statuses[review.connection.id] = .changes }
        } catch { self.error = error.localizedDescription; dismissReview() }
        busy = false
    }
    func markSynced(_ id: UUID) {
        automaticPaused.remove(id)
        statuses[id] = .online; syncedAt[id] = Date(); pendingFiles.remove(id)
        UserDefaults.standard.set(syncedAt[id], forKey: "overleaf.synced." + id.uuidString)
    }
    func writerLease(_ project: OverleafConnection) throws -> OverleafWriterLease {
        let key = OverleafSource.Key(profile: project.profileID, project: project.projectID, document: project.projectID)
        try key.validate()
        return try OverleafWriterLease(file: OverleafWriterLease.lock(for: key, under: directory.appendingPathComponent("Live")))
    }

}

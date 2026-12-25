import Foundation
import CryptoKit
import AppKit

/// Sidebar organisation only. Source paths and compiler inputs never change.
enum TeXCollections {
    struct Group: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        var name: String
        var parent: UUID? = nil
        var paths: [String] = []
        var expanded = true
    }
    static func location(_ root: URL) -> URL {
        let key = SHA256.hash(data: Data(root.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("local.remile.app/Collections/" + key + ".json")
    }
    static func read(_ root: URL) -> [Group] {
        guard let data = try? Data(contentsOf: location(root)), data.count < 2_000_000 else { return [] }
        return (try? JSONDecoder().decode([Group].self, from: data)) ?? []
    }
    static func write(_ groups: [Group], root: URL) throws {
        let url = location(root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(groups).write(to: url, options: .atomic)
    }
    static func assigning(_ paths: [String], to id: UUID?, groups: [Group], allowed: Set<String>) -> [Group] {
        let paths = Set(paths).intersection(allowed)
        guard id == nil || groups.contains(where: { $0.id == id }) else { return groups }
        return groups.map { group in
            var updated = group
            updated.paths = Set(group.paths).subtracting(paths).union(group.id == id ? paths : []).sorted()
            return updated
        }
    }
    static func moving(_ ids: Set<UUID>, under parent: UUID?, groups: [Group]) -> [Group]? {
        let known = Set(groups.map(\.id))
        guard ids.isSubset(of: known), parent == nil || known.contains(parent!) else { return nil }
        var ancestors = Set<UUID>(), cursor = parent
        while let id = cursor {
            guard ancestors.insert(id).inserted, !ids.contains(id) else { return nil }
            cursor = groups.first(where: { $0.id == id })?.parent
        }
        return groups.map { group in
            var item = group, cursor = group.parent, seen = Set<UUID>(), hasSelectedAncestor = false
            while let id = cursor, seen.insert(id).inserted { if ids.contains(id) { hasSelectedAncestor = true; break }; cursor = groups.first(where: { $0.id == id })?.parent }
            if ids.contains(item.id) && !hasSelectedAncestor { item.parent = parent }; return item
        }
    }
    static func removing(_ id: UUID, groups: [Group]) -> [Group] {
        let parent = groups.first(where: { $0.id == id })?.parent
        return groups.filter { $0.id != id }.map { group in var item = group; if item.parent == id { item.parent = parent }; return item }
    }

}

extension TeXProject {
    func addCollection(parent: UUID? = nil) {
        guard !compiling else { return }
        newItemError = nil; newItemDraft = NewItemDraft(kind: .collection(parent))
    }
    func refreshGroups() async {
        guard let sharedGroups else { return }
        let opened = root
        for delay in [0, 1, 3, 8] {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, root == opened else { return }
            let before = groupSnapshot, local = collections
            do {
                let latest = try await Task.detached(priority: .utility) {
                    try sharedGroups.refresh(local: local)
                }.value
                guard !Task.isCancelled, root == opened, groupSnapshot == before else { return }
                guard let latest else {
                    if before != nil { throw TeXFileSystem.Failure(errorDescription: "Wait for storage to sync before editing Groups.") }
                    continue
                }
                guard latest.revision >= (before?.revision ?? 0) else {
                    throw TeXFileSystem.Failure(errorDescription: "Wait for storage to sync before editing Groups.")
                }
                let collapsed = Set(collections.filter { !$0.expanded }.map(\.id))
                let groups = latest.value.map { var group = $0; group.expanded = !collapsed.contains(group.id); return group }
                groupSnapshot = latest
                if collections != groups {
                    collections = groups
                    try TeXCollections.write(groups, root: root)
                }
                return
            } catch {
                if delay == 8, root == opened, !Task.isCancelled { message = "Could not refresh Groups: " + error.localizedDescription }
            }
        }
    }

    func saveCollections(_ groups: [TeXCollections.Group]) throws {
        if let sharedGroups {
            do { groupSnapshot = try sharedGroups.save(groups, expected: groupSnapshot) }
            catch {
                Task { await refreshGroups() }
                throw error
            }
        }
        if groupSnapshot != nil {
            try? TeXCollections.write(groups, root: root)
        } else {
            try TeXCollections.write(groups, root: root)
        }
        collections = groups
    }

    func setCollectionExpansion(_ groups: [TeXCollections.Group]) {
        collections = groups
        try? TeXCollections.write(groups, root: root)
    }

    func updateCollections(_ value: [TeXCollections.Group]) {
        do { try saveCollections(value) }
        catch { message = "Could not save the sidebar arrangement: " + error.localizedDescription }
    }
    func collect(_ path: String, in id: UUID?) { updateCollections(TeXCollections.assigning([path], to: id, groups: collections, allowed: Set(treeFiles))) }
    func chooseCollectionFiles(_ id: UUID) {
        guard let collection = collections.first(where: { $0.id == id }) else { return }
        let panel = NSOpenPanel(); panel.title = "Add files to " + collection.name; panel.prompt = "Add"; panel.directoryURL = root
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        let selected = Set(panel.urls.map(\.standardizedFileURL))
        let paths = treeFiles.filter { selected.contains(root.appendingPathComponent($0).standardizedFileURL) }
        updateCollections(TeXCollections.assigning(paths, to: id, groups: collections, allowed: Set(treeFiles)))
    }
}

extension TeXProject {
    func refreshProjectChoices() {
        guard let sharedGroups else { return }
        let mains: TeXSharedStore<String> = sharedGroups.topic("main")
        let choices: TeXSharedStore<ReferenceCitationPreferences.Choice> = sharedGroups.topic("citations")
        let remembered = (UserDefaults.standard.dictionary(forKey: "latex.mainDocuments") as? [String: String])?[root.path]
        do {
            if let snapshot = try mains.refresh(local: remembered.flatMap { buffers[$0] == nil ? nil : $0 }),
               snapshot.revision >= (mainSnapshot?.revision ?? 0) {
                mainSnapshot = snapshot
                let path = snapshot.value
                if path != main, buffers[path] != nil, path.lowercased().hasSuffix(".tex") { main = path }
            }
        } catch { message = "Could not refresh the main document: " + error.localizedDescription }
        let local = ReferenceCitationPreferences.read(root.path)
        do {
            if let snapshot = try choices.refresh(local: local == .init() ? nil : local),
               snapshot.revision >= (citationSnapshot?.revision ?? 0) {
                citationSnapshot = snapshot
                if local != snapshot.value {
                    ReferenceCitationPreferences.write(snapshot.value, context: root.path)
                    citations.invalidate()
                }
            }
        } catch { message = "Could not refresh citation settings: " + error.localizedDescription }
    }

    func chooseMain(_ path: String) {
        guard buffers[path] != nil, path.lowercased().hasSuffix(".tex") else { return }
        if let sharedGroups {
            let store: TeXSharedStore<String> = sharedGroups.topic("main")
            do { mainSnapshot = try store.save(path, expected: mainSnapshot) }
            catch { refreshProjectChoices(); message = error.localizedDescription; return }
        }
        main = path
    }

    func chooseCitations(_ choice: ReferenceCitationPreferences.Choice) throws {
        if let sharedGroups {
            let store: TeXSharedStore<ReferenceCitationPreferences.Choice> = sharedGroups.topic("citations")
            do { citationSnapshot = try store.save(choice, expected: citationSnapshot) }
            catch { refreshProjectChoices(); throw error }
        }
        ReferenceCitationPreferences.write(choice, context: root.path)
        citations.invalidate()
    }
}

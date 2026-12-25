import AppKit

/// Each Mac writes its own file so concurrent cloud updates to different terms are kept.
@MainActor final class EditorDictionaryStore {
    static let shared = EditorDictionaryStore()
    private static let localKey = "editor.personalDictionary.changes"
    private static let scopeKey = "editor.personalDictionary.storage"
    typealias Changes = [String: Change]

    struct Change: Codable, Equatable, Sendable {
        let word: String
        let date: Date
        let removed: Bool
    }

    private let defaults: UserDefaults
    private var local: Changes
    private var peers: Changes
    private var scope: URL
    private var observers: [NSObjectProtocol] = []
    private var refreshTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var refreshAgain = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        scope = StorageLocation.root(defaults: defaults)
        let words = EditorDictionary(defaults.string(forKey: EditorDictionary.preference) ?? "").words
        var legacy: Changes = [:]
        for word in words.compactMap(EditorDictionary.term) {
            legacy[EditorDictionary.key(word)] = Change(word: word, date: .distantPast, removed: false)
        }
        let saved = defaults.data(forKey: Self.localKey).flatMap { try? JSONDecoder().decode(Changes.self, from: $0) }
        local = saved ?? legacy
        peers = saved != nil && defaults.string(forKey: Self.scopeKey) == scope.path ? legacy : [:]
        if saved == nil { persist() }
    }

    func start() {
        guard observers.isEmpty else { return }
        for name in [StoragePaths.changed, NSApplication.didBecomeActiveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    func change(_ text: String, remove: Bool = false) {
        guard let word = EditorDictionary.term(text) else { return }
        useCurrentStorage()
        let key = EditorDictionary.key(word)
        let previous = Self.merge(local, peers)[key]
        let date = max(Date(), previous?.date.addingTimeInterval(0.001) ?? .distantPast)
        local[key] = Change(word: word, date: date, removed: remove)
        persist()
        refresh()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(local) { defaults.set(data, forKey: Self.localKey) }
        updatePreference()
    }

    private func updatePreference() {
        let words = Self.merge(local, peers).values.filter { !$0.removed }.map(\.word)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.joined(separator: "\n")
        if defaults.string(forKey: EditorDictionary.preference) != words { defaults.set(words, forKey: EditorDictionary.preference) }
        if defaults.string(forKey: Self.scopeKey) != scope.path { defaults.set(scope.path, forKey: Self.scopeKey) }
    }

    private func useCurrentStorage() {
        let root = StorageLocation.root(defaults: defaults)
        guard root != scope else { return }
        watchTask?.cancel(); watchTask = nil
        scope = root; peers = [:]
        updatePreference()
    }

    func refresh() {
        useCurrentStorage()
        guard refreshTask == nil else { refreshAgain = true; return }
        let root = scope, changes = local
        let machine = StorageLocation.machineID(defaults: defaults)
        let sharedStorage = defaults.string(forKey: StorageLocation.preference) != nil
        let needsWatch = watchTask == nil
        refreshTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                try? Self.synchronise(changes, root: root, machine: machine, requireStorageMarker: sharedStorage, watch: needsWatch)
            }.value
            guard let self else { return }
            if scope == root, let result {
                peers = Self.merge(peers, result.entries)
                updatePreference()
                if let watcher = result.watcher {
                    watchTask = Task { [weak self] in
                        defer { watcher.cancel() }
                        for await _ in watcher.events {
                            guard !Task.isCancelled else { return }
                            self?.refresh()
                        }
                        if !Task.isCancelled { self?.watchTask = nil }
                    }
                }
            }
            refreshTask = nil
            if refreshAgain { refreshAgain = false; refresh() }
        }
    }

    nonisolated static func merge(_ left: Changes, _ right: Changes) -> Changes {
        left.merging(right) { a, b in
            if a.date != b.date { return a.date > b.date ? a : b }
            if a.removed != b.removed { return a.removed ? a : b }
            return a.word <= b.word ? a : b
        }
    }

    nonisolated static func synchronise(_ changes: Changes, root: URL, machine: String, requireStorageMarker: Bool = false,
                                       watch: Bool = false) throws -> (entries: Changes, watcher: DirectoryChanges?) {
        let manager = FileManager.default
        guard UUID(uuidString: machine) != nil else { throw CocoaError(.fileReadCorruptFile) }
        if requireStorageMarker, !manager.fileExists(atPath: root.appendingPathComponent("remile-storage.json").path) {
            throw CocoaError(.fileNoSuchFile)
        }
        let folder = root.appendingPathComponent("PersonalDictionary", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let watcher = watch ? try DirectoryChanges(folder) : nil
        let ownName = machine + ".json", own = folder.appendingPathComponent(ownName)
        let filenames = try manager.contentsOfDirectory(atPath: folder.path)
        let journals = Set(filenames.compactMap { name -> String? in
            let candidate = name.hasPrefix(".") && name.hasSuffix(".json.icloud") ? String(name.dropFirst().dropLast(7)) : name
            guard candidate.hasSuffix(".json"), UUID(uuidString: String(candidate.dropLast(5))) != nil else { return nil }
            return candidate
        })
        var entries: Changes = [:]
        var published: Changes = [:]
        for name in journals {
            let file = folder.appendingPathComponent(name)
            do {
                let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? Int.max) <= 2_000_000 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let data = try StoragePaths.readDocument(file)
                guard data.count <= 2_000_000 else { throw CocoaError(.fileReadCorruptFile) }
                let decoded = try JSONDecoder().decode(Changes.self, from: data)
                let valid = decoded.filter { key, change in
                    EditorDictionary.term(change.word) == change.word && EditorDictionary.key(change.word) == key
                }
                if name == ownName {
                    guard valid == decoded else { throw CocoaError(.fileReadCorruptFile) }
                    published = valid
                }
                entries = merge(entries, valid)
            } catch {
                if name == ownName { throw error }
            }
        }
        let next = merge(published, changes)
        if next != published {
            try JSONEncoder().encode(next).write(to: own, options: .atomic)
        }
        return (merge(entries, changes), watcher)
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        watchTask?.cancel()
        refreshTask?.cancel()
    }
}

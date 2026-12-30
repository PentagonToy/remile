import AppKit
import Combine

struct ShelterNote: Identifiable {
    let url: URL
    let title: String
    let folder: String
    let modified: Date

    var id: URL { url }

    func matches(_ query: String) -> Bool {
        query.isEmpty || title.localizedStandardContains(query) || folder.localizedStandardContains(query)
    }
}

@MainActor
final class ShelterVault: ObservableObject {
    let reader: ReadingSession
    @Published private(set) var tree = ShelterTree(notes: [], folders: [])
    var notes: [ShelterNote] { tree.notes }
    @Published private(set) var busy = true
    @Published private(set) var error: String?
    @Published private(set) var newNoteFocus: URL?
    private let defaults: UserDefaults
    private var operation: Task<Void, Never>?
    private var refreshQueued = false
    private var vaultAccess: (bookmark: Data, url: URL)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reader = ReadingSession(allowsWindowTabs: false, autosavesText: true) {
            if ShelterStorage.linkedVault(defaults: defaults) != nil {
                try ShelterStorage.requireAvailable(defaults: defaults)
            }
        }
    }

    deinit { vaultAccess?.url.stopAccessingSecurityScopedResource() }

    private func restoreVaultAccess() {
        let bookmark = defaults.data(forKey: ShelterStorage.vaultBookmarkPreference)
        if let vaultAccess, vaultAccess.bookmark == bookmark,
           vaultAccess.url.resolvingSymlinksInPath().standardizedFileURL.path == ShelterStorage.linkedVault(defaults: defaults)?.standardizedFileURL.path { return }
        vaultAccess?.url.stopAccessingSecurityScopedResource()
        vaultAccess = nil
        if let bookmark, let url = ShelterStorage.bookmarkedVault(defaults: defaults), url.startAccessingSecurityScopedResource() {
            vaultAccess = (bookmark, url)
        }
    }

    var folder: URL {
        ShelterStorage.folder(defaults: defaults)
    }
    var isOperating: Bool { operation != nil }
    var linkedVaultName: String? { ShelterStorage.linkedVault(defaults: defaults)?.lastPathComponent }

    func refresh() {
        if isOperating { refreshQueued = true; return }
        perform { folder in
            self.tree = try await self.scan(folder)
            let notes = self.notes
            if let current = self.reader.url {
                if notes.contains(where: { $0.url == current }), self.reader.textSaveError != nil {
                    self.reader.flushTextAutosave(retryFailedSave: true)
                }
                guard !self.reader.dirty, self.reader.isComposingText?() != true else { return }
                if notes.contains(where: { $0.url == current }) {
                    let data = try await Self.read(current)
                    try self.reader.reloadCleanMarkdown(at: current, data: data)
                    return
                }
                self.reader.close()
            }
            if let newest = notes.first { try await self.openNote(newest.url) }
        }
    }

    func open(_ note: ShelterNote, completion: ((String?) -> Void)? = nil) {
        guard reader.url != note.url else { completion?(nil); return }
        perform(completion: completion) { root in
            let url = try self.checkedItem(.note(note), in: root)
            try await self.openNote(url)
        }
    }

    func create() { create(in: reader.url.map { relativeFolder(of: $0) } ?? "") }

    func create(in relativePath: String, named title: String? = nil, source: String = "",
                open: Bool = true, completion: ((String?) -> Void)? = nil) {
        perform(completion: completion) { folder in
            if open { try self.flushBeforeChangingFile() }
            let data = Data(source.utf8)
            let note = try await Task.detached(priority: .userInitiated) {
                let parent = try Self.checkedFolder(relativePath, in: folder)
                return try Self.create(in: parent, named: title, data: data)
            }.value
            if open {
                try self.reader.open(note, data: data, recordRecent: false)
                self.newNoteFocus = note
            }
            self.tree = try await self.scan(folder)
        }
    }

    func refreshForAutomation() async throws -> URL {
        guard !isOperating else { throw Failure("Wait for Shelter to finish its current operation.") }
        restoreVaultAccess()
        try ShelterStorage.requireAvailable(defaults: defaults)
        let root = folder
        let current = try await scan(root)
        guard root == folder, !isOperating else { throw Failure("Shelter changed. List its files and try again.") }
        tree = current
        busy = false
        return root
    }

    func createFolder(_ name: String, under relativePath: String, completion: ((String?) -> Void)? = nil) {
        perform(completion: completion) { folder in
            try await Task.detached(priority: .userInitiated) {
                let title = try Self.validName(name)
                let parent = try Self.checkedFolder(relativePath, in: folder)
                if relativePath.isEmpty { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
                try FileManager.default.createDirectory(at: parent.appendingPathComponent(title, isDirectory: true),
                                                       withIntermediateDirectories: false)
            }.value
            self.tree = try await self.scan(folder)
        }
    }

    func relativeFolder(of note: URL) -> String {
        let prefix = folder.standardizedFileURL.path + "/"
        let parent = note.deletingLastPathComponent().standardizedFileURL.path
        return parent.hasPrefix(prefix) ? String(parent.dropFirst(prefix.count)) : ""
    }

    func rename(_ note: ShelterNote, to title: String, completion: ((String?) -> Void)? = nil) {
        perform(completion: completion) { folder in
            let source = try self.checkedItem(.note(note), in: folder)
            let destination = source.deletingLastPathComponent()
                .appendingPathComponent(try Self.validName(title)).appendingPathExtension(source.pathExtension)
            try self.relocate(source, to: destination)
            self.tree = try await self.scan(folder)
        }
    }

    func renameFolder(_ path: String, to title: String, completion: ((String?) -> Void)? = nil) {
        perform(completion: completion) { folder in
            let source = try self.checkedItem(.folder(path), in: folder)
            let destination = source.deletingLastPathComponent().appendingPathComponent(try Self.validName(title), isDirectory: true)
            try self.relocate(source, to: destination)
            self.tree = try await self.scan(folder)
        }
    }

    enum Item {
        case note(ShelterNote)
        case folder(String)

        var id: String {
            switch self {
            case .note(let note): note.url.path
            case .folder(let path): "folder:" + path
            }
        }

        var name: String {
            switch self {
            case .note(let note): note.title
            case .folder(let path): (path as NSString).lastPathComponent
            }
        }

        func accepts(_ folder: String) -> Bool {
            switch self {
            case .note(let note): folder != note.folder
            case .folder(let path):
                folder != path && !folder.hasPrefix(path + "/") && folder != (path as NSString).deletingLastPathComponent
            }
        }
    }

    func items(withIDs ids: Set<String>) -> [Item] {
        let folders = tree.folders.filter { ids.contains(Item.folder($0).id) }.map(Item.folder)
        let notes = notes.filter { ids.contains($0.url.path) }.map(Item.note)
        return Self.topLevelItems(folders + notes)
    }

    static func topLevelItems(_ items: [Item]) -> [Item] {
        let folders = Set(items.compactMap { item -> String? in
            if case .folder(let path) = item { return path }
            return nil
        })
        var seen = Set<String>()
        return items.filter { item in
            let parent: String
            switch item {
            case .folder(let path): parent = (path as NSString).deletingLastPathComponent
            case .note(let note): parent = note.folder
            }
            return seen.insert(item.id).inserted && !ShelterTree.parents(of: parent).contains(where: folders.contains)
        }
    }

    private func checkedItem(_ item: Item, in root: URL) throws -> URL {
        switch item {
        case .folder(let path):
            guard !path.isEmpty else { throw Failure("Choose a folder inside Shelter.") }
            return try Self.checkedFolder(path, in: root)
        case .note(let note):
            guard tree.notes.contains(where: { $0.url == note.url }) else { throw Failure("This note is no longer in Shelter.") }
            let parent = try Self.checkedFolder(note.folder, in: root)
            let url = parent.appendingPathComponent(note.url.lastPathComponent)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard url.standardizedFileURL == note.url.standardizedFileURL, values.isRegularFile == true,
                  values.isSymbolicLink != true else { throw Failure("This note is no longer in Shelter.") }
            return url
        }
    }

    private func affectedNote(_ source: URL) -> String? {
        guard let open = reader.url else { return nil }
        if open.standardizedFileURL == source.standardizedFileURL { return "" }
        let prefix = source.standardizedFileURL.path + "/"
        let path = open.standardizedFileURL.path
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    func move(_ item: Item, into destination: String, completion: ((String?) -> Void)? = nil) {
        move([item], into: destination, completion: completion)
    }

    func move(_ items: [Item], into destination: String, completion: ((String?) -> Void)? = nil) {
        perform(completion: completion) { root in
            let changes = try self.movePlan(items, into: destination, root: root)
            if changes.contains(where: { self.affectedNote($0.source) != nil }) { try self.flushBeforeChangingFile() }
            try await self.apply(changes, root: root) { source, target in
                try self.relocate(source, to: target)
            }
        }
    }

    func movePlan(_ items: [Item], into destination: String, root: URL) throws -> [(source: URL, target: URL)] {
        let items = Self.topLevelItems(items)
        guard !items.isEmpty, items.allSatisfy({ $0.accepts(destination) }) else {
            throw Failure("Choose a different destination folder.")
        }
        let parent = try Self.checkedFolder(destination, in: root)
        let sources = try checkedSources(items, root: root)
        let caseSensitive = try parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == true
        var names = Set<String>()
        return try sources.map { source in
            let name = source.lastPathComponent
            let key = caseSensitive ? name : name.lowercased()
            let target = parent.appendingPathComponent(name, isDirectory: source.hasDirectoryPath)
            try StorageFileAccess.requireWritable(target)
            guard names.insert(key).inserted, !FileManager.default.fileExists(atPath: target.path) else {
                throw Failure("An item named “\(name)” would be duplicated in the destination.")
            }
            return (source, target)
        }
    }

    func trash(_ item: Item, completion: ((String?) -> Void)? = nil) {
        trash([item], completion: completion)
    }

    func trash(_ items: [Item], completion: ((String?) -> Void)? = nil) {
        perform(completion: completion) { root in
            let sources = try self.checkedSources(items, root: root)
            if sources.contains(where: { self.affectedNote($0) != nil }) { try self.flushBeforeChangingFile() }
            try await self.apply(sources, root: root) { source in
                let openNote = self.affectedNote(source)
                let moved = try await NSWorkspace.shared.recycle([source])
                guard !moved.isEmpty else { throw Failure("Shelter couldn’t move “\(source.lastPathComponent)” to the Trash.") }
                if openNote != nil { self.reader.close() }
            }
        }
    }

    func showInFinder(_ items: [Item]) {
        let urls = items.map { item in
            switch item {
            case .note(let note): note.url
            case .folder(let path): folder.appendingPathComponent(path, isDirectory: true)
            }
        }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    func checkedSources(_ items: [Item], root: URL) throws -> [URL] {
        let sources = try Self.topLevelItems(items).map { try checkedItem($0, in: root) }
        for source in sources { try StorageFileAccess.requireWritable(source) }
        return sources
    }

    private func apply<Element>(_ items: [Element], root: URL, change: (Element) async throws -> Void) async throws {
        var completed = 0
        do {
            for item in items {
                try await change(item)
                completed += 1
            }
        } catch {
            if let current = try? await scan(root) { tree = current }
            if completed > 0 { throw Failure("Changed \(completed) of \(items.count) items. \(error.localizedDescription)") }
            throw error
        }
        tree = try await scan(root)
    }

    private func relocate(_ source: URL, to destination: URL) throws {
        guard source != destination else { return }
        let openNote = affectedNote(source)
        if openNote != nil { try flushBeforeChangingFile() }
        try StorageFileAccess.requireWritable(source)
        try FileManager.default.moveItem(at: source, to: destination)
        if let suffix = openNote {
            let url = suffix.isEmpty ? destination : destination.appendingPathComponent(suffix)
            try reader.open(url, data: reader.bytes, recordRecent: false)
        }
    }

    func clearNewNoteFocus() {
        newNoteFocus = nil
    }

    private func flushBeforeChangingFile() throws {
        reader.flushTextAutosave()
        guard !reader.dirty else {
            throw Failure("Save a copy of your open edits before changing notes.")
        }
    }

    private func openNote(_ url: URL) async throws {
        let data = try await Self.read(url)
        try reader.open(url, data: data, recordRecent: false)
    }

    private func perform(completion: ((String?) -> Void)? = nil, _ action: @escaping (URL) async throws -> Void) {
        guard operation == nil else {
            completion?("Wait for Shelter to finish its current operation.")
            return
        }
        restoreVaultAccess()
        let folder = self.folder
        busy = true
        error = nil
        operation = Task {
            defer {
                operation = nil
                if refreshQueued {
                    refreshQueued = false
                    refresh()
                } else {
                    busy = false
                }
            }
            do {
                try ShelterStorage.requireAvailable(defaults: defaults)
                try await action(folder)
            } catch {
                self.error = error.localizedDescription
            }
            completion?(self.error)
        }
    }

    private func scan(_ folder: URL) async throws -> ShelterTree {
        let linked = ShelterStorage.linkedVault(defaults: defaults) != nil
        return try await Task.detached(priority: .userInitiated) {
            try Self.list(in: folder, excludingVaultMarker: linked)
        }.value
    }

    private nonisolated static func read(_ url: URL) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try StoragePaths.readDocument(url)
        }.value
    }

    nonisolated static func list(in folder: URL, excludingVaultMarker: Bool = false) throws -> ShelterTree {
        guard try checkFolder(folder) else { return ShelterTree(notes: [], folders: []) }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        var enumerationError: Error?
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                    enumerationError = error
                    return false
                }) else { throw Failure("Could not read the Shelter vault.") }
        let rootPath = folder.standardizedFileURL.path
        let markerPath = excludingVaultMarker ? rootPath + "/" + ShelterStorage.markerName : nil
        var notes: [ShelterNote] = []
        var folders: [String] = []
        for case let entry as URL in entries {
            guard let values = try? entry.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
            let url = entry.standardizedFileURL
            guard url.path.hasPrefix(rootPath + "/"), url.path != markerPath else { continue }
            if values.isDirectory == true, values.isPackage != true {
                folders.append(String(url.path.dropFirst(rootPath.count + 1)))
                continue
            }
            guard values.isRegularFile == true, ["md", "markdown"].contains(url.pathExtension.lowercased()) else { continue }
            let parent = url.deletingLastPathComponent().path
            let group = parent.hasPrefix(rootPath + "/") ? String(parent.dropFirst(rootPath.count + 1)) : ""
            notes.append(ShelterNote(url: url, title: url.deletingPathExtension().lastPathComponent,
                                     folder: group, modified: values.contentModificationDate ?? .distantPast))
        }
        if let enumerationError { throw enumerationError }
        notes.sort {
            if $0.modified != $1.modified { return $0.modified > $1.modified }
            return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
        }
        return ShelterTree(notes: notes, folders: folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    nonisolated static func create(in folder: URL, named title: String? = nil, data: Data = Data()) throws -> URL {
        let filename = try title.map { proposed -> String in
            let name = try validName(proposed)
            let ext = (name as NSString).pathExtension.lowercased()
            return ["md", "markdown"].contains(ext) ? name : name + ".md"
        }
        if try !checkFolder(folder) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        if let filename {
            let url = folder.appendingPathComponent(filename, isDirectory: false)
            do { try data.write(to: url, options: .withoutOverwriting) }
            catch let error as CocoaError where error.code == .fileWriteFileExists {
                throw Failure("A note with that name already exists.")
            }
            return url
        }
        for number in 1...10_000 {
            let name = number == 1 ? "Untitled.md" : "Untitled \(number).md"
            let url = folder.appendingPathComponent(name, isDirectory: false)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw Failure("Rename an untitled note to make room for a new one.")
    }

    nonisolated static func rename(_ url: URL, to proposedTitle: String) throws -> URL {
        let title = try validName(proposedTitle)
        let destination = url.deletingLastPathComponent().appendingPathComponent(title).appendingPathExtension(url.pathExtension)
        guard destination != url else { return url }
        try StorageFileAccess.requireWritable(url)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }

    private nonisolated static func validName(_ proposed: String) throws -> String {
        let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw Failure("Enter a name without a leading dot or path characters.")
        }
        return name
    }

    private nonisolated static func checkedFolder(_ relativePath: String, in root: URL) throws -> URL {
        let exists = try checkFolder(root)
        guard !relativePath.isEmpty else { return root }
        guard exists else { throw Failure("This folder is no longer in Shelter.") }
        var current = root
        for component in relativePath.split(separator: "/", omittingEmptySubsequences: false) {
            guard !component.isEmpty, !component.hasPrefix(".") else { throw Failure("Choose a folder inside Shelter.") }
            current = current.appendingPathComponent(String(component), isDirectory: true)
            guard try checkFolder(current) else { throw Failure("This folder is no longer in Shelter.") }
        }
        return current
    }

    private nonisolated static func checkFolder(_ folder: URL) throws -> Bool {
        do {
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw Failure("Shelter needs a folder inside your remile storage.")
            }
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
}

import Foundation

/// Project entities keep their server identity across path changes.
struct OverleafLiveTree: Codable, Sendable {
    enum Kind: String, Codable { case folder, document, file }
    struct Entry: Codable, Equatable, Sendable {
        let kind: Kind
        let parent: String
        let name: String
        let revision: Int?
    }
    struct File: Equatable, Sendable {
        let path: String
        let kind: Kind
        let revision: Int?
        var text: Bool { kind == .document && OverleafSourceFiles.source(path) }
        var attachment: Bool { kind != .folder && !text }
    }
    typealias JSON = OverleafLiveWire.JSON
    let root: String
    private var entries: [String: Entry] = [:]
    // Older tree journals have no digests. The first download establishes their baseline.
    var attachmentDigests: [String: String]?
    static let eventNames: Set<String> = [
        "reciveNewDoc", "reciveNewFile", "reciveNewFolder", "removeEntity",
        "renameEntity", "moveEntity", "reciveEntityRename", "reciveEntityMove"
    ]

    init(project: JSON, expectedID: String) throws {
        guard project["_id"].string == expectedID else { throw OverleafLiveWire.Failure.protocolMismatch }
        let roots = project["rootFolder"].array ?? [project["rootFolder"]]
        guard roots.count == 1, let folder = roots.first, folder != .null else { throw OverleafLiveWire.Failure.protocolMismatch }
        root = folder["_id"].string ?? expectedID
        guard Self.validID(root) else { throw OverleafLiveWire.Failure.protocolMismatch }
        try addChildren(folder, parent: root, depth: 0)
        _ = try files()
    }

    private static func validID(_ value: String) -> Bool {
        value.utf8.count == 24 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func name(_ value: JSON) throws -> String {
        guard let name = value.string, !name.isEmpty, name != ".", name != "..", name.utf8.count <= 255,
              !name.contains("/"), !name.contains("\\"), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw OverleafLiveWire.Failure.protocolMismatch
        }
        return name
    }

    private mutating func add(_ value: JSON, kind: Kind, parent: String) throws -> String {
        guard let id = value["_id"].string, Self.validID(id), id != root, entries[id] == nil,
              entries.count < 10_000 else { throw OverleafLiveWire.Failure.protocolMismatch }
        entries[id] = Entry(kind: kind, parent: parent, name: try Self.name(value["name"]), revision: value["rev"].integer)
        return id
    }

    private mutating func addChildren(_ folder: JSON, parent: String, depth: Int) throws {
        guard depth < 32 else { throw OverleafLiveWire.Failure.protocolMismatch }
        for (key, kind) in [("docs", Kind.document), ("fileRefs", .file), ("folders", .folder)] {
            for entity in folder[key].array ?? [] {
                let id = try add(entity, kind: kind, parent: parent)
                if kind == .folder { try addChildren(entity, parent: id, depth: depth + 1) }
            }
        }
    }

    func parent(of id: String) -> String? { entries[id]?.parent }

    func files() throws -> [String: File] {
        guard Self.validID(root), entries.count <= 10_000, entries[root] == nil else {
            throw OverleafLiveWire.Failure.protocolMismatch
        }
        var result: [String: File] = [:], paths = Set<String>()
        func path(_ id: String, depth: Int) throws -> String {
            if id == root { return "" }
            guard depth < 32, Self.validID(id), let entry = entries[id],
                  entry.parent == root || entries[entry.parent]?.kind == .folder else {
                throw OverleafLiveWire.Failure.protocolMismatch
            }
            let prefix = try path(entry.parent, depth: depth + 1)
            let name = try Self.name(.string(entry.name))
            return prefix.isEmpty ? name : prefix + "/" + name
        }
        for (id, entry) in entries {
            let path = try path(id, depth: 0)
            guard path.utf8.count <= 4096 else { throw OverleafLiveWire.Failure.protocolMismatch }
            guard OverleafSourceFiles.validPath(path) else { continue }
            guard paths.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw OverleafLiveWire.Failure.protocolMismatch
            }
            result[id] = File(path: path, kind: entry.kind, revision: entry.revision)
        }
        return result
    }

    /// The caller applies the edited manifest only after validating its complete layout.
    mutating func apply(_ event: OverleafLiveSocket.Event) throws -> String? {
        guard let id = event.args.first?.string else { throw OverleafLiveWire.Failure.changedTree }
        let value = event.args.dropFirst().first ?? .null
        switch event.name {
        case "reciveNewDoc", "reciveNewFile", "reciveNewFolder":
            let kind: Kind = event.name == "reciveNewDoc" ? .document : event.name == "reciveNewFile" ? .file : .folder
            if kind == .file, let fileID = value["_id"].string, let previous = entries[fileID], previous.kind == .file {
                entries[fileID] = Entry(kind: .file, parent: id, name: try Self.name(value["name"]), revision: value["rev"].integer)
                return fileID
            }
            let child = try add(value, kind: kind, parent: id)
            if kind == .folder { try addChildren(value, parent: child, depth: 1) }
            return kind == .file ? child : nil
        case "removeEntity":
            guard entries[id] != nil else { throw OverleafLiveWire.Failure.changedTree }
            var removed = Set([id])
            for _ in 0..<32 {
                let children = entries.compactMap { removed.contains($0.value.parent) && !removed.contains($0.key) ? $0.key : nil }
                if children.isEmpty { break }
                removed.formUnion(children)
            }
            for key in removed { entries[key] = nil }
        case "renameEntity", "reciveEntityRename":
            guard let entry = entries[id] else { throw OverleafLiveWire.Failure.changedTree }
            entries[id] = Entry(kind: entry.kind, parent: entry.parent, name: try Self.name(value), revision: entry.revision)
        case "moveEntity", "reciveEntityMove":
            guard let entry = entries[id], let parent = value.string else { throw OverleafLiveWire.Failure.changedTree }
            entries[id] = Entry(kind: entry.kind, parent: parent, name: entry.name, revision: entry.revision)
        default:
            throw OverleafLiveWire.Failure.changedTree
        }
        return nil
    }
}

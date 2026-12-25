import Foundation

struct ShelterTree {
    struct Row: Identifiable {
        enum Item {
            case folder(path: String, expanded: Bool)
            case note(ShelterNote)
        }

        let item: Item
        let depth: Int

        var id: String {
            switch item {
            case .folder(let path, _): return "folder:" + path
            case .note(let note): return note.url.path
            }
        }
    }

    let notes: [ShelterNote]
    let folders: [String]
    private let notesByFolder: [String: [ShelterNote]]
    private let childrenByFolder: [String: [String]]

    init(notes: [ShelterNote], folders: [String]) {
        self.notes = notes
        self.folders = folders
        notesByFolder = Dictionary(grouping: notes, by: \.folder)
        childrenByFolder = Dictionary(grouping: folders) { path in
            path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
        }
    }

    static func parents(of folder: String) -> [String] {
        let parts = folder.split(separator: "/")
        return parts.indices.map { parts.prefix($0 + 1).joined(separator: "/") }
    }

    func rows(query: String, expanded: Set<String>) -> [Row] {
        let visible: Set<String>?
        let groups: [String: [ShelterNote]]
        if query.isEmpty {
            visible = nil
            groups = notesByFolder
        } else {
            groups = notesByFolder.compactMapValues { siblings in
                let matches = siblings.filter { $0.matches(query) }
                return matches.isEmpty ? nil : matches
            }
            let matching = Set(folders.filter { $0.localizedStandardContains(query) })
            visible = Set(matching.union(groups.keys).flatMap(Self.parents))
        }
        var rows: [Row] = []
        func appendChildren(of parent: String, depth: Int) {
            for path in childrenByFolder[parent, default: []] where visible?.contains(path) != false {
                let open = expanded.contains(path) || visible != nil
                rows.append(Row(item: .folder(path: path, expanded: open), depth: depth))
                if open { appendChildren(of: path, depth: depth + 1) }
            }
            let siblings = groups[parent, default: []].sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            for note in siblings {
                rows.append(Row(item: .note(note), depth: depth))
            }
        }
        appendChildren(of: "", depth: 0)
        return rows
    }
}

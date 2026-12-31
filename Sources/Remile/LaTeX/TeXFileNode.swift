import Foundation

struct TeXFileNode: Identifiable {
    let path: String
    let name: String
    var children: [TeXFileNode]?
    var id: String { path }

    static func tree(_ paths: [String], folders: [String] = []) -> [Self] {
        // Register each parent once, even when thousands of files share its path.
        var children: [String: [(path: String, name: String)]] = [:]
        var seen = Set<String>()
        func insert(_ path: String) {
            var current = path
            while !current.isEmpty, seen.insert(current).inserted {
                let slash = current.lastIndex(of: "/")
                let parent = slash.map { String(current[..<$0]) } ?? ""
                let name = slash.map { String(current[current.index(after: $0)...]) } ?? current
                children[parent, default: []].append((current, name))
                current = parent
            }
        }
        for folder in folders {
            insert(folder)
            if children[folder] == nil { children[folder] = [] }
        }
        for path in paths { insert(path) }
        func build(_ parent: String) -> [Self] {
            var nodes = (children.removeValue(forKey: parent) ?? []).map { path, name in
                Self(path: path, name: name, children: children[path] == nil ? nil : build(path))
            }
            nodes.sort { left, right in
                let leftIsFolder = left.children != nil, rightIsFolder = right.children != nil
                return leftIsFolder == rightIsFolder ? left.name.localizedStandardCompare(right.name) == .orderedAscending : leftIsFolder
            }
            return nodes
        }
        return build("")
    }
}

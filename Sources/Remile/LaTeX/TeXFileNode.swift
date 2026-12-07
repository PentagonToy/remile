import Foundation

struct TeXFileNode: Identifiable {
    let path: String
    let name: String
    var children: [TeXFileNode]?
    var id: String { path }
    static func tree(_ paths: [String], folders: [String] = []) -> [Self] {
        let directories = Set(folders)
        func build(_ paths: [String], prefix: String) -> [Self] {
            let groups = Dictionary(grouping: paths) {
                $0.dropFirst(prefix.count).split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
            }
            let nodes = groups.map { name, paths in
                let path = prefix + name
                let descendants = paths.filter { $0 != path }
                let isFolder = directories.contains(path) || !descendants.isEmpty
                return Self(path: path, name: name, children: isFolder ? build(descendants, prefix: path + "/") : nil)
            }
            return nodes.sorted { left, right in
                let leftIsFolder = left.children != nil, rightIsFolder = right.children != nil
                return leftIsFolder == rightIsFolder ? left.name.localizedStandardCompare(right.name) == .orderedAscending : leftIsFolder
            }
        }
        return build(Array(directories.union(paths)), prefix: "")
    }
}

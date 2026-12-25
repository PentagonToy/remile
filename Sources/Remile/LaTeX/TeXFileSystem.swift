import Foundation

enum TeXFileSystem {
    struct Failure: LocalizedError { let errorDescription: String? }
    static func url(_ path: String, root: URL) throws -> URL {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { throw Failure(errorDescription: "Invalid project path.") }
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let result = base.appendingPathComponent(path).standardizedFileURL
        guard result.resolvingSymlinksInPath().path.hasPrefix(base.path + "/") else { throw Failure(errorDescription: "The path leaves the project.") }
        return result
    }
    static func move(root: URL, from: String, to: String) throws {
        let source = try url(from, root: root), destination = try url(to, root: root)
        guard source != destination, !destination.path.hasPrefix(source.path + "/"), !FileManager.default.fileExists(atPath: destination.path) else { throw Failure(errorDescription: "The destination already exists or is inside this folder.") }
        try StorageFileAccess.requireWritable(source)
        try StorageFileAccess.requireWritable(destination)
        try FileManager.default.moveItem(at: source, to: destination)
    }
    static func paths(_ root: URL) throws -> [String] {
        try snapshot(root, includeFolders: false).paths
    }
    static func folders(_ root: URL) throws -> [String] {
        try snapshot(root, includeFiles: false).folders
    }
    static func snapshot(_ root: URL, includeFiles: Bool = true, includeFolders: Bool = true,
                         visitFile: ((URL, String, Int?) throws -> Void)? = nil) throws -> (paths: [String], folders: [String]) {
        let base = root.resolvingSymlinksInPath()
        var keys: Set<URLResourceKey> = [.isSymbolicLinkKey]
        if includeFiles { keys.insert(.isRegularFileKey) }
        if includeFolders { keys.insert(.isDirectoryKey) }
        if visitFile != nil { keys.insert(.fileSizeKey) }
        var traversalError: Error?
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsHiddenFiles], errorHandler: { _, error in
            traversalError = error
            return false
        }) else { throw CocoaError(.fileReadUnknown) }
        var paths: [String] = [], folders: [String] = []
        for case let url as URL in items {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: keys)
            // The enumerator does not descend into symlinks. Skipping descendants here can skip the next folder.
            if values.isSymbolicLink == true { continue }
            if includeFiles, values.isRegularFile == true {
                guard paths.count < 10_000 else { throw CocoaError(.fileReadTooLarge) }
                let path = String(url.resolvingSymlinksInPath().path.dropFirst(base.path.count + 1))
                paths.append(path)
                try visitFile?(url, path, values.fileSize)
            } else if includeFolders, values.isDirectory == true {
                guard folders.count < 9_999 else { throw CocoaError(.fileReadTooLarge) }
                folders.append(String(url.resolvingSymlinksInPath().path.dropFirst(base.path.count + 1)))
            }
        }
        if let traversalError { throw traversalError }
        return (paths.sorted(), folders.sorted())
    }
    static func reference(_ path: String) -> String { path.hasSuffix(".tex") ? String(path.dropLast(4)) : path }
    static func topLevel(_ paths: [String]) -> [String] {
        let selected = Set(paths.map { $0[...] })
        var seen = Set<Substring>()
        return paths.filter { path in
            seen.insert(path[...]).inserted && !hasSelectedAncestor(of: path[...], in: selected)
        }
    }

    static func expandedFiles(_ selection: [String], in files: [String]) -> [String] {
        guard !selection.isEmpty else { return [] }
        let selected = Set(selection.map { $0[...] })
        return files.filter { selected.contains($0[...]) || hasSelectedAncestor(of: $0[...], in: selected) }
    }

    private static func hasSelectedAncestor(of path: Substring, in selected: Set<Substring>) -> Bool {
        var ancestor = path
        while let separator = ancestor.lastIndex(of: "/") {
            ancestor = ancestor[..<separator]
            if selected.contains(ancestor) { return true }
        }
        return false
    }
    static func importFile(_ source: URL, root: URL, folder: String) throws -> String {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard source.isFileURL, values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? Int.max) <= 64 * 1024 * 1024 else { throw Failure(errorDescription: "Add files up to 64 MB each.") }
        let path = folder.isEmpty ? source.lastPathComponent : folder + "/" + source.lastPathComponent
        let target = try url(path, root: root)
        try StorageFileAccess.requireWritable(target)
        guard !FileManager.default.fileExists(atPath: target.path) else { throw Failure(errorDescription: "A file with this name already exists.") }
        try FileManager.default.copyItem(at: source, to: target); return path
    }
}

import Foundation
import CryptoKit

/// Snapshot copying is shared by compilation and source export. Original files are never changed.
enum TeXSourceSnapshot {
    enum Mode { case regular, projectCheck, embeddedCheck, usageReview }

    private static func relativePath(_ url: URL, under root: URL) throws -> String {
        let prefix = root.path + "/"
        let path = url.path.hasPrefix(prefix) ? url.path : url.resolvingSymlinksInPath().path
        guard path.hasPrefix(prefix) else { throw CocoaError(.fileReadInvalidFileName) }
        return String(path.dropFirst(prefix.count))
    }

    // Text comes from the editor. Track all other inputs, including graphics that
    // may be replaced outside remile without changing the project's file list.
    struct Asset: Equatable, Sendable {
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int
    }

    static func assets(root: URL, buffers: [String: String]) throws -> [String: Asset] {
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        var failed = false
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
            options: [.skipsHiddenFiles], errorHandler: { _, _ in failed = true; return false }) else {
            throw CocoaError(.fileReadUnknown)
        }
        var assets: [String: Asset] = [:]
        var count = 0, bytes = buffers.values.reduce(0) { $0 + $1.utf8.count }
        for case let file as URL in items {
            var info = stat()
            guard lstat(file.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
            count += 1
            bytes += Int(info.st_size)
            let type = info.st_mode & S_IFMT
            guard type == S_IFREG || type == S_IFDIR, count <= 10000, bytes <= 512 * 1024 * 1024 else {
                throw CocoaError(.fileReadTooLarge)
            }
            let path = try relativePath(file, under: root)
            if type == S_IFDIR {
                // Saving a text buffer atomically also changes its parent directory's timestamp.
                assets[path] = Asset(inode: info.st_ino, size: 0, seconds: 0, nanos: 0)
            } else if buffers[path] == nil {
                assets[path] = Asset(inode: info.st_ino, size: info.st_size,
                                     seconds: info.st_ctimespec.tv_sec, nanos: info.st_ctimespec.tv_nsec)
            }
        }
        guard !failed else { throw CocoaError(.fileReadUnknown) }
        return assets
    }

    static func write(root: URL, buffers: [String: String], to destination: URL, mode: Mode = .regular) throws {
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path), !destination.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else { throw CocoaError(.fileWriteFileExists) }
        guard let items = manager.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { throw CocoaError(.fileReadUnknown) }
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        var count = 0, size = buffers.values.reduce(0) { $0 + $1.utf8.count }
        for case let url as URL in items {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]); count += 1; size += values.fileSize ?? 0
            guard values.isSymbolicLink != true, count <= 10000, size <= 512 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            let path = try relativePath(url, under: root), target = destination.appendingPathComponent(path)
            if values.isDirectory != true, excludes(url, mode: mode) { continue }
            if values.isDirectory == true { try manager.createDirectory(at: target, withIntermediateDirectories: true) }
            else if buffers[path] == nil { try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true); try manager.copyItem(at: url, to: target) }
        }
        for (file, source) in buffers {
            if excludes(URL(fileURLWithPath: file), mode: mode) { continue }
            guard source.utf8.count <= 4_000_000, !file.hasPrefix("/"), !file.split(separator: "/").contains("..") else { throw CocoaError(.fileReadInvalidFileName) }
            try source.write(to: destination.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
    }
    private static func excludes(_ url: URL, mode: Mode) -> Bool {
        guard mode != .regular else { return false }
        let ext = url.pathExtension.lowercased()
        if mode == .embeddedCheck, ["bib", "bbl", "bst"].contains(ext) { return true }
        if mode == .usageReview, ["bbl", "blg", "acn", "acr", "alg", "glo", "gls", "glg"].contains(ext) { return true }
        return ["aux", "bcf", "blg", "toc", "out", "lof", "lot", "fls", "fdb_latexmk", "log"].contains(ext)
            || url.lastPathComponent.hasSuffix(".run.xml") || url.lastPathComponent.hasSuffix(".synctex.gz")
    }
    /// Compare the actual copied files, including non-text assets, without retaining a second project in memory.
    static func manifest(at root: URL) throws -> [String: String] {
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        func checksum(_ url: URL) throws -> String {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var digest = SHA256()
            while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty { digest.update(data: chunk) }
            return digest.finalize().map { String(format: "%02x", $0) }.joined()
        }
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            throw CocoaError(.fileReadUnknown)
        }
        var files: [String: String] = [:]
        for case let url as URL in items {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
            guard values.isRegularFile == true else { continue }
            files[try relativePath(url, under: root)] = try checksum(url)
        }
        return files
    }

    static func export(root: URL, buffers: [String: String], to output: URL, mode: Mode = .regular,
                       expectedFiles: [String: String]? = nil) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: output.path), !output.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else { throw CocoaError(.fileWriteFileExists) }
        let folder = manager.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("local.remile.app/Exports/" + UUID().uuidString)
        defer { try? manager.removeItem(at: folder) }
        let snapshot = folder.appendingPathComponent(root.lastPathComponent)
        try write(root: root, buffers: buffers, to: snapshot, mode: mode)
        if let expectedFiles, try manifest(at: snapshot) != expectedFiles {
            throw TeXFileSystem.Failure(errorDescription: "Project files changed since the submission check. Run the check again before exporting.")
        }
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); process.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--keepParent", snapshot.path, output.path]; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

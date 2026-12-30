import Foundation
import CryptoKit

/// Snapshot copying is shared by compilation and source export. Original files are never changed.
enum TeXSourceSnapshot {
    enum Mode { case regular, projectCheck, embeddedCheck, usageReview }

    static func write(root: URL, buffers: [String: String], to destination: URL, mode: Mode = .regular) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path), !destination.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else { throw CocoaError(.fileWriteFileExists) }
        guard let items = manager.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { throw CocoaError(.fileReadUnknown) }
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        var count = 0, size = buffers.values.reduce(0) { $0 + $1.utf8.count }
        for case let url as URL in items {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]); count += 1; size += values.fileSize ?? 0
            guard values.isSymbolicLink != true, count <= 10000, size <= 512 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            let path = String(url.path.dropFirst(root.path.count + 1)), target = destination.appendingPathComponent(path)
            if values.isDirectory != true, excludes(url, mode: mode) { continue }
            if values.isDirectory == true { try manager.createDirectory(at: target, withIntermediateDirectories: true) }
            else { try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true); try manager.copyItem(at: url, to: target) }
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
            files[String(url.path.dropFirst(root.path.count + 1))] = try checksum(url)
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

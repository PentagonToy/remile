import Darwin
import Foundation

enum SurfBrowserDownloads {
    static func pdfs(in directory: URL, excluding known: Set<URL> = []) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [], options: [.skipsHiddenFiles]
        ).filter { url in
            guard url.pathExtension.lowercased() == "pdf", !known.contains(url),
                  let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return attributes.isRegularFile == true && attributes.isSymbolicLink != true
        }
    }

    /// Browsers usually rename a finished download to .pdf. Check the end marker for browsers that write in place.
    static func completedPDF(at url: URL) throws -> Data? {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var original = stat()
        guard fstat(descriptor, &original) == 0,
              (original.st_mode & S_IFMT) == S_IFREG,
              original.st_size <= ReferencePaperLookup.pdfLimit else { return nil }
        try handle.seek(toOffset: UInt64(max(0, original.st_size - 1_024)))
        let tail = try handle.read(upToCount: 1_024) ?? Data()
        guard let eof = tail.range(of: Data("%%EOF".utf8), options: .backwards),
              tail[eof.upperBound...].allSatisfy({ [0, 9, 10, 12, 13, 32].contains($0) }) else { return nil }

        try handle.seek(toOffset: 0)
        let data = try handle.read(upToCount: Int(original.st_size)) ?? Data()
        var after = stat()
        guard fstat(descriptor, &after) == 0, after.st_size == original.st_size,
              after.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec,
              data.count == original.st_size else { return nil }
        return data
    }
}

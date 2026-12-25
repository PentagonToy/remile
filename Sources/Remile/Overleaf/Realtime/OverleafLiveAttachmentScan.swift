import Darwin
import Foundation

/// Reuse verified bytes only while the file identity and both timestamps match.
enum OverleafLiveAttachmentScan {
    struct Measurement: Sendable {
        fileprivate let stamp: Stamp
        let digest: String
    }

    fileprivate struct Stamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init?(_ url: URL) {
            var value = stat()
            guard Darwin.lstat(url.path, &value) == 0 else { return nil }
            self.init(value)
        }

        init?(_ descriptor: Int32) {
            var value = stat()
            guard Darwin.fstat(descriptor, &value) == 0 else { return nil }
            self.init(value)
        }

        private init?(_ value: stat) {
            guard (value.st_mode & S_IFMT) == S_IFREG,
                  (0...Int64(OverleafSourceFiles.fileLimit)).contains(value.st_size) else { return nil }
            device = value.st_dev; inode = value.st_ino; size = value.st_size
            modifiedSeconds = value.st_mtimespec.tv_sec; modifiedNanoseconds = value.st_mtimespec.tv_nsec
            changedSeconds = value.st_ctimespec.tv_sec; changedNanoseconds = value.st_ctimespec.tv_nsec
        }
    }

    static func digest(_ bytes: Data) throws -> String {
        SourceDigest.hex(try SourceDigest.cancellableSHA256(bytes))
    }

    static func scan(paths: [String], root: URL, cached: [String: Measurement]) throws -> [String: Measurement] {
        var result: [String: Measurement] = [:]
        for path in paths {
            try Task.checkCancellation()
            guard let url = try? TeXFileSystem.url(path, root: root),
                  url.resolvingSymlinksInPath() == url.standardizedFileURL, let before = Stamp(url) else { continue }
            if let previous = cached[path], previous.stamp == before {
                result[path] = previous
                continue
            }
            let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { continue }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? file.close() }
            guard Stamp(descriptor) == before,
                  let bytes = try? (file.read(upToCount: Int(before.size) + 1) ?? Data()),
                  bytes.count == before.size, Stamp(url) == before else { continue }
            result[path] = Measurement(stamp: before, digest: try digest(bytes))
        }
        return result
    }
}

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

    private struct ChangedFile: Sendable {
        let path: String
        let url: URL
        let stamp: Stamp
    }

    static func scan(paths: [String], root: URL, cached: [String: Measurement]) async throws -> [String: Measurement] {
        let (unchanged, changed) = try await DocumentWorkerPool.shared.run {
            var unchanged: [String: Measurement] = [:]
            var changed: [ChangedFile] = []
            for path in paths {
                try Task.checkCancellation()
                guard let url = try? TeXFileSystem.url(path, root: root),
                      url.resolvingSymlinksInPath() == url.standardizedFileURL, let stamp = Stamp(url) else { continue }
                if let previous = cached[path], previous.stamp == stamp { unchanged[path] = previous }
                else { changed.append(.init(path: path, url: url, stamp: stamp)) }
            }
            return (unchanged, changed)
        }
        guard !changed.isEmpty else { return unchanged }

        return try await withThrowingTaskGroup(of: (String, Measurement?).self) { group in
            var remaining = changed.makeIterator()
            func add(_ item: ChangedFile, to group: inout ThrowingTaskGroup<(String, Measurement?), Error>) {
                group.addTask { (item.path, try await DocumentWorkerPool.shared.run { try measure(item) }) }
            }
            for _ in 0..<min(DocumentWorkerPool.limit, changed.count) {
                if let item = remaining.next() { add(item, to: &group) }
            }
            var result = unchanged
            for try await (path, measurement) in group {
                result[path] = measurement
                if let item = remaining.next() { add(item, to: &group) }
            }
            return result
        }
    }

    private static func measure(_ item: ChangedFile) throws -> Measurement? {
        let descriptor = Darwin.open(item.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        let before = item.stamp
        guard Stamp(descriptor) == before else { return nil }
        do {
            guard let hash = try SourceDigest.cancellableSHA256(file, byteCount: Int(before.size)),
                  Stamp(descriptor) == before, Stamp(item.url) == before else { return nil }
            return Measurement(stamp: before, digest: SourceDigest.hex(hash))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }
}

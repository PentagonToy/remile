import Foundation

/// Protect text entered after the last working-copy save, including while Git is running.
struct OverleafDraft: Codable {
    struct Recovery: Sendable {
        let path: String
        let file: URL

        struct Preview: Sendable {
            let source: String
            let change: NSRange?
        }

        func preview(comparedTo current: String, near caret: Int) throws -> Preview {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw OverleafSourceFiles.Failure.invalid }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: OverleafDraft.textLimit + 1) ?? Data()
            guard data.count <= OverleafDraft.textLimit, let saved = String(data: data, encoding: .utf8) else {
                throw OverleafSourceFiles.Failure.invalid
            }
            try Task.checkCancellation()
            var nearest: NSRange?, distance = Int.max, shift = 0
            var differences: [NSRange] = []
            let offset = max(0, min(caret, current.utf16.count))
            let edits = (try? OverleafSourceText.edits(from: current, to: saved)) ?? []
            for edit in edits {
                let end = edit.offset + edit.deleted.utf16.count
                let length = edit.inserted.utf16.count
                let gap = max(edit.offset - offset, offset - end, 0)
                if length > 0 {
                    let range = NSRange(location: edit.offset + shift, length: length)
                    differences.append(range)
                    if gap < distance { nearest = range; distance = gap }
                }
                shift += length - edit.deleted.utf16.count
            }
            guard let nearest else { return Preview(source: saved, change: nil) }
            let lines = (saved as NSString).lineRange(for: nearest)
            let related = differences.filter { NSIntersectionRange($0, lines).length > 0 }
            return Preview(source: saved, change: related.reduce(nearest, NSUnionRange))
        }
    }
    static let textLimit = 4_000_000
    private static let recoveryPath = ".git/remile-draft-recovery"
    let path: String
    let base: String
    let text: String

    private enum CodingKeys: String, CodingKey { case path, base, text, prefix, suffix, previous, edited }

    private init(path: String, base: String, text: String) {
        self.path = path
        self.base = base
        self.text = text
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        path = try values.decode(String.self, forKey: .path)
        if let legacyBase = try values.decodeIfPresent(String.self, forKey: .base) {
            base = legacyBase
            text = try values.decode(String.self, forKey: .text)
        } else {
            let prefix = try values.decode(String.self, forKey: .prefix)
            let suffix = try values.decode(String.self, forKey: .suffix)
            base = prefix + (try values.decode(String.self, forKey: .previous)) + suffix
            text = prefix + (try values.decode(String.self, forKey: .edited)) + suffix
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(path, forKey: .path)
        var base = base, text = text
        try base.withUTF8 { previous in
            try text.withUTF8 { edited in
                let limit = min(previous.count, edited.count)
                var prefix = Self.sharedBytes(previous, edited, limit: limit, fromEnd: false)
                while prefix > 0 && (Self.continuation(in: previous, at: prefix) || Self.continuation(in: edited, at: prefix)) {
                    prefix -= 1
                }
                var suffix = Self.sharedBytes(previous, edited, limit: limit - prefix, fromEnd: true)
                while suffix > 0 && (Self.continuation(in: previous, at: previous.count - suffix) ||
                                    Self.continuation(in: edited, at: edited.count - suffix)) {
                    suffix -= 1
                }
                // One atomic record remains sufficient to recover both versions.
                if prefix + suffix >= 4096 {
                    try values.encode(String(decoding: previous.prefix(prefix), as: UTF8.self), forKey: .prefix)
                    try values.encode(String(decoding: previous.suffix(suffix), as: UTF8.self), forKey: .suffix)
                    try values.encode(String(decoding: previous[prefix..<previous.count - suffix], as: UTF8.self), forKey: .previous)
                    try values.encode(String(decoding: edited[prefix..<edited.count - suffix], as: UTF8.self), forKey: .edited)
                } else {
                    try values.encode(String(decoding: previous, as: UTF8.self), forKey: .base)
                    try values.encode(String(decoding: edited, as: UTF8.self), forKey: .text)
                }
            }
        }
    }

    private static func continuation(in bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Bool {
        index < bytes.count && bytes[index] & 0xC0 == 0x80
    }

    private static func sharedBytes(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>,
                                    limit: Int, fromEnd: Bool) -> Int {
        let block = 4096
        var count = 0
        while limit - count >= block {
            let startA = fromEnd ? a.count - count - block : count
            let startB = fromEnd ? b.count - count - block : count
            guard memcmp(a.baseAddress!.advanced(by: startA), b.baseAddress!.advanced(by: startB), block) == 0 else { break }
            count += block
        }
        while count < limit {
            let indexA = fromEnd ? a.count - count - 1 : count
            let indexB = fromEnd ? b.count - count - 1 : count
            guard a[indexA] == b[indexB] else { break }
            count += 1
        }
        return count
    }

    static func directory(_ root: URL) -> URL { root.appendingPathComponent(".git/remile-drafts") }

    private static func file(_ path: String, root: URL) -> URL {
        directory(root).appendingPathComponent(SourceDigest.sha256(path) + ".json")
    }

    static func write(path: String, base: String, text: String, root: URL) throws {
        if SourceDigest.same(base, text) { try remove(path, root: root); return }
        guard OverleafSourceFiles.validPath(path), base.utf8.count <= textLimit, text.utf8.count <= textLimit else { throw OverleafSourceFiles.Failure.invalid }
        let directory = try TeXFileSystem.url(".git/remile-drafts", root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(Self(path: path, base: base, text: text)).write(to: file(path, root: root), options: .atomic)
    }

    static func remove(_ path: String, root: URL) throws {
        do { try FileManager.default.removeItem(at: file(path, root: root)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
    }

    private static func entries(_ root: URL) throws -> [URL] {
        let dir = try TeXFileSystem.url(".git/remile-drafts", root: root)
        do {
            return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
                .filter { $0.pathExtension == "json" }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    static func hasEntries(_ root: URL) throws -> Bool { try !entries(root).isEmpty }

    static func recoveredCopies(_ root: URL) throws -> URL? {
        let directory = try TeXFileSystem.url(recoveryPath, root: root)
        do {
            let copies = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            return copies.isEmpty ? nil : directory
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    static func keepRecoveryCopy(path: String, text: String, root: URL) throws -> Recovery {
        guard text.utf8.count <= textLimit else { throw OverleafSourceFiles.Failure.invalid }
        return try keepRecoveryCopy(path: path, contents: Data(text.utf8), root: root)
    }

    static func keepRecoveryCopy(path: String, contents: Data, root: URL) throws -> Recovery {
        guard OverleafSourceFiles.validPath(path), contents.count <= OverleafSourceFiles.fileLimit else {
            throw OverleafSourceFiles.Failure.invalid
        }
        let identity = SourceDigest.sha256(path + "|" + SourceDigest.hex(try SourceDigest.cancellableSHA256(contents)))
        let directory = try TeXFileSystem.url(recoveryPath + "/" + identity, root: root)
        let manager = FileManager.default
        let destination = directory.appendingPathComponent((path as NSString).lastPathComponent)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if manager.fileExists(atPath: destination.path) {
            let values = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == contents.count,
                  try Data(contentsOf: destination) == contents else { throw OverleafSourceFiles.Failure.invalid }
        } else {
            try contents.write(to: destination, options: .atomic)
        }
        return Recovery(path: path, file: destination)
    }

    static func restore(_ root: URL, keepHeldLiveSource: Bool = false) throws -> URL? {
        for entry in try entries(root) {
            try Task.checkCancellation()
            var draft: Self?
            do {
                let decoded = try Self.read(entry, root: root)
                draft = decoded
                try decoded.apply(root: root, keepHeldLiveSource: keepHeldLiveSource)
                try FileManager.default.removeItem(at: entry)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try archive(entry, draft: draft, root: root)
            }
        }
        return try recoveredCopies(root)
    }

    private static func read(_ entry: URL, root: URL) throws -> Self {
        let attributes = try entry.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              (attributes.fileSize ?? Int.max) <= textLimit * 12 + 16_384 else { throw OverleafSourceFiles.Failure.invalid }
        let draft = try JSONDecoder().decode(Self.self, from: Data(contentsOf: entry))
        guard OverleafSourceFiles.validPath(draft.path), OverleafSourceFiles.source(draft.path),
              entry.lastPathComponent == file(draft.path, root: root).lastPathComponent,
              draft.base.utf8.count <= textLimit, draft.text.utf8.count <= textLimit else {
            throw OverleafSourceFiles.Failure.invalid
        }
        return draft
    }

    private func apply(root: URL, keepHeldLiveSource: Bool) throws {
        let target = try TeXFileSystem.url(path, root: root)
        let targetAttributes = try target.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard targetAttributes.isRegularFile == true, targetAttributes.isSymbolicLink != true,
              (targetAttributes.fileSize ?? Int.max) <= Self.textLimit else { throw OverleafSourceFiles.Failure.invalid }
        let current = try String(contentsOf: target, encoding: .utf8)
        if !SourceDigest.same(current, text) {
            let restored = keepHeldLiveSource && SourceDigest.same(current, base)
                ? text : try OverleafSourceText.merge(base: base, local: text, remote: current)
            try restored.write(to: target, atomically: true, encoding: .utf8)
        }
    }

    private static func archive(_ entry: URL, draft: Self?, root: URL) throws {
        let directory = try TeXFileSystem.url(recoveryPath + "/" + UUID().uuidString, root: root)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            try manager.moveItem(at: entry, to: directory.appendingPathComponent("draft.json"))
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
        if let draft {
            let name = (draft.path as NSString).lastPathComponent
            // The original journal remains available if a readable copy cannot be written.
            try? Data(draft.text.utf8).write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
        }
    }
}

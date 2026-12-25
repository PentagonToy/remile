import Foundation

enum EditorSourceMutation {
    static let limit = 4_000_000

    struct Failure: LocalizedError {
        let code: String
        let message: String
        let currentSHA256: String?

        init(_ code: String, _ message: String, currentSHA256: String? = nil) {
            self.code = code
            self.message = message
            self.currentSHA256 = currentSHA256
        }

        var errorDescription: String? { message }

        func response(file: String) -> [String: Any] {
            var result: [String: Any] = ["ok": false, "code": code, "error": message, "file": file]
            if let currentSHA256 { result["currentSHA256"] = currentSHA256 }
            return result
        }
    }

    struct Edit {
        let beforeSHA256: String
        let sha256: String
        let source: String
        let range: NSRange?

        var changed: Bool { beforeSHA256 != sha256 }

        func response(dryRun: Bool) -> [String: Any] {
            var result: [String: Any] = ["ok": true, "sha256": sha256, "beforeSHA256": beforeSHA256,
                                         "changed": changed, "saved": false, "dryRun": dryRun]
            if let range { result["range"] = ["start": range.location, "length": range.length] }
            return result
        }
    }

    static func editOnDisk(_ request: EditorBridge.Request, file: EditorSourceRead.DiskFile) throws -> [String: Any] {
        try StorageFileAccess.requireWritable(file.url)
        let current = try file.snapshot()
        let edit = try prepare(request, current: current.source)
        let dryRun = request.dryRun == true
        if edit.changed, !dryRun {
            var bytes = current.hasUTF8Marker ? EditorSourceRead.utf8Marker : Data()
            bytes.append(contentsOf: edit.source.utf8)
            try StorageFileAccess.replace(file.url, with: bytes) { coordinated in
                let refreshed = try file.snapshot()
                let hash = SourceDigest.sha256(refreshed.source)
                guard coordinated.standardizedFileURL == file.url.standardizedFileURL, hash == edit.beforeSHA256,
                      refreshed.hasUTF8Marker == current.hasUTF8Marker else {
                    throw Failure("source_conflict", "The saved file changed. Read it again before editing.", currentSHA256: hash)
                }
            }
        }
        var result = edit.response(dryRun: dryRun)
        result["origin"] = "disk"
        result["saved"] = !dryRun
        result["file"] = file.path
        result["root"] = file.root?.path
        return result
    }

    static func prepare(_ request: EditorBridge.Request, current: String, revision: String? = nil) throws -> Edit {
        let hash = SourceDigest.sha256(current)
        guard let expected = request.expectedSHA256 else {
            throw Failure("invalid_arguments", "Provide --expected-sha256 from read.")
        }
        guard expected == (revision ?? hash) else {
            throw Failure("source_conflict", "The source changed since read. Read it again and review the edit before retrying.", currentSHA256: revision ?? hash)
        }
        guard let replacement = request.source, replacement.utf8.count <= limit else {
            throw Failure("invalid_source", "Use UTF-8 source up to 4 MB.")
        }
        let range: NSRange?
        let source: String
        if ["edit", "edit-path"].contains(request.operation) {
            let text = current as NSString
            let selected: NSRange
            switch (request.find, request.start, request.length) {
            case (let target?, nil, nil) where !target.isEmpty:
                selected = text.range(of: target, options: .literal)
                guard selected.location != NSNotFound else {
                    throw Failure("match_not_found", "The literal text did not match. Read the file or provide a UTF-16 range.")
                }
                let next = selected.location + 1
                guard text.range(of: target, options: .literal, range: NSRange(location: next, length: text.length - next)).location == NSNotFound else {
                    throw Failure("ambiguous_match", "The literal text matched more than once. Include more context or provide a UTF-16 range.")
                }
            case (nil, let start?, let length) where start >= 0 && start <= text.length:
                let count = length ?? 0
                guard count >= 0, count <= text.length - start else {
                    throw Failure("invalid_range", "The UTF-16 range is outside the current source.")
                }
                selected = NSRange(location: start, length: count)
            default:
                throw Failure("invalid_arguments", "Use a non-empty --find or a valid --start with optional --length.")
            }
            let bounds = [selected.location, NSMaxRange(selected)]
            guard bounds.allSatisfy({ $0 == text.length || text.rangeOfComposedCharacterSequence(at: $0).location == $0 }) else {
                throw Failure("invalid_range", "Choose UTF-16 offsets on character boundaries.")
            }
            source = text.replacingCharacters(in: selected, with: replacement)
            range = selected
        } else {
            source = replacement
            range = nil
        }
        guard source.utf8.count <= limit else { throw Failure("invalid_source", "The resulting source exceeds 4 MB.") }
        return Edit(beforeSHA256: hash, sha256: SourceDigest.sha256(source), source: source, range: range)
    }
}

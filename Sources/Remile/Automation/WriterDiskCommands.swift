import AppKit

@MainActor enum WriterDiskCommands {
    struct Edit {
        let text: EditorSourceMutation.Edit
        let fingerprint: String
        let bytes: Data?
    }

    static func read(_ url: URL, excerpt: EditorSourceRead.Excerpt?) async throws -> [String: Any] {
        let (archive, fingerprint) = try await Task.detached(priority: .utility) { try WriterModel.readPackage(url) }.value
        let model = WriterModel()
        try await WriterForeignImport.load(archive, into: model)
        let source = model.storage.string
        var result = try excerpt?.fields(in: source) ?? ["source": source]
        result["ok"] = true
        result["file"] = url.path
        result["kind"] = "writer"
        result["origin"] = "disk"
        result["sha256"] = fingerprint
        result["sha256Scope"] = "DOCX file"
        return result
    }

    static func prepare(_ request: EditorBridge.Request, at url: URL) async throws -> Edit {
        try StorageFileAccess.requireWritable(url)
        let (archive, fingerprint) = try await Task.detached(priority: .utility) { try WriterModel.readPackage(url) }.value
        guard let expected = request.expectedSHA256 else {
            throw EditorSourceMutation.Failure("invalid_arguments", "Provide --expected-sha256 from read.")
        }
        guard expected == fingerprint else {
            throw EditorSourceMutation.Failure("source_conflict", "This DOCX changed. Read it again before editing.", currentSHA256: fingerprint)
        }
        let model = WriterModel()
        try await WriterForeignImport.load(archive, into: model)
        let edit = try WriterCommands.editText(request, model: model, revision: fingerprint, dryRun: false)
        guard edit.changed else { return Edit(text: edit, fingerprint: fingerprint, bytes: nil) }
        guard !archive.entries.contains(where: { $0.name.lowercased().hasPrefix("_xmlsignatures/") }) else {
            throw EditorSourceMutation.Failure("signed_document", "This DOCX has a digital signature. Edit a separate unsigned copy.")
        }

        let bytes: Data
        if let foreignDocument = model.foreignDocument {
            guard let updated = try foreignDocument.updating(model) else {
                throw EditorSourceMutation.Failure("copy_required", "This change needs a separate DOCX copy. Open the document in Writer to review it.")
            }
            bytes = updated
        } else {
            let canvas = WriterCanvas(model: model)
            model.canvas = canvas
            defer { canvas.suspend() }
            bytes = try WriterArchive.encode(model)
        }
        guard bytes.count <= 32_000_000 else { throw ReferenceFailure("This Writer document exceeds 32 MB.") }
        return Edit(text: edit, fingerprint: fingerprint, bytes: bytes)
    }

    static func finish(_ edit: Edit, at url: URL, dryRun: Bool) throws -> [String: Any] {
        var result = edit.text.response(dryRun: dryRun)
        result["file"] = url.path
        result["kind"] = "writer"
        result["origin"] = "disk"
        result["saved"] = !dryRun
        result["sha256Scope"] = "DOCX file"
        result["beforeSHA256"] = edit.fingerprint
        result["sha256"] = edit.fingerprint
        if dryRun { result["proposedTextSHA256"] = edit.text.sha256 }
        else if let bytes = edit.bytes {
            let fingerprint = SourceDigest.hex(try SourceDigest.cancellableSHA256(bytes))
            try StorageFileAccess.replace(url, with: bytes) { destination in
                let current = try WriterModel.digestFile(destination)
                guard destination.standardizedFileURL == url.standardizedFileURL, current == edit.fingerprint else {
                    throw EditorSourceMutation.Failure("source_conflict", "This DOCX changed. Read it again before editing.", currentSHA256: current)
                }
            }
            result["sha256"] = fingerprint
        }
        return result
    }
}

import Foundation

enum SurfFolder {
    static func bookmark(_ folder: URL) throws -> Data {
        try StorageFileAccess.folderBookmark(folder)
    }

    static func resolve(_ data: Data) -> URL? {
        StorageFileAccess.resolveFolderBookmark(data)
    }

    static func preview(localPDF url: URL, for paper: ReferenceRecord) throws -> ReferencePDFResolver.Found {
        let data = try ReferencePDFResolver.readLocal(url, for: paper)
        return .init(data: data, source: url, version: "Local PDF")
    }

    static func save(_ data: Data, title: String, in folder: URL) throws -> URL {
        try save(title: title, in: folder) { try data.write(to: $0, options: .withoutOverwriting) }
    }

    static func save(stagedPDF: URL, title: String, in folder: URL) throws -> URL {
        try save(title: title, in: folder) { try FileManager.default.copyItem(at: stagedPDF, to: $0) }
    }

    private static func save(title: String, in folder: URL, stage: (URL) throws -> Void) throws -> URL {
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        guard folder.isFileURL, (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw ReferenceFailure("Choose an available folder to save the PDF.")
        }
        let illegal = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        let cleaned = title.components(separatedBy: illegal).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let stem = cleaned.isEmpty ? "Paper" : String(cleaned.unicodeScalars.prefix(55))
        let temporary = folder.appendingPathComponent(".remile-surf-" + UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: temporary) }
        try stage(temporary)
        for number in 1...999 {
            let suffix = number == 1 ? "" : " (\(number))"
            let destination = folder.appendingPathComponent(stem + suffix + ".pdf")
            do {
                try files.moveItem(at: temporary, to: destination)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw ReferenceFailure("Choose another folder for this PDF.")
    }
}

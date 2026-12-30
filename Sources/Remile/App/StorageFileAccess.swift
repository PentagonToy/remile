import Foundation

enum StorageFileAccess {
    static let readOnlyPreference = "storage.readOnlyReference"

    static func folderBookmark(_ folder: URL) throws -> Data {
        do { return try folder.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) }
        catch { return try folder.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil) }
    }

    static func resolveFolderBookmark(_ data: Data) -> URL? {
        guard !data.isEmpty else { return nil }
        var stale = false
        return (try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: data, options: [.withoutUI], bookmarkDataIsStale: &stale))
    }

    static func requireWritable(_ file: URL, defaults: UserDefaults = .standard) throws {
        guard let path = defaults.string(forKey: readOnlyPreference), path.hasPrefix("/") else { return }
        let root = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        let destination = file.resolvingSymlinksInPath().standardizedFileURL.path
        if destination == root || destination.hasPrefix(root + "/") {
            throw NSError(domain: "Remile", code: 1, userInfo: [NSLocalizedDescriptionKey: "This library is read only. Save a copy outside the library."])
        }
    }

    enum SaveFailure: Error { case changed }

    static func replace(_ url: URL, with bytes: Data, validating validate: (URL) throws -> Void) throws {
        let target = url.resolvingSymlinksInPath().standardizedFileURL
        var coordinationError: NSError?, writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { coordinated in
            do {
                try Task.checkCancellation()
                try requireWritable(coordinated)
                try validate(coordinated)
                try bytes.write(to: coordinated, options: .atomic)
            } catch { writeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }
}

import Foundation

@MainActor enum OverleafReviewCommands {
    static func handle(
        connection: OverleafConnection, root: URL, project: TeXProject?, format: String?, output: String?,
        library: OverleafLibrary
    ) async -> [String: Any] {
        do {
            try OverleafReviewAccess.requireEnabled()
            let buffers =
                project?.buffers ?? library.warmProject.flatMap { $0.root.path == root.path ? $0.buffers : nil } ?? [:]
            let format =
                format ?? output.map {
                    URL(fileURLWithPath: $0).pathExtension.lowercased() == "zip"
                        ? "bundle" : URL(fileURLWithPath: $0).pathExtension.lowercased() == "md" ? "markdown" : "json"
                } ?? "json"
            let bundle: URL?
            if format == "bundle" {
                guard let output, output.hasPrefix("/"),
                    URL(fileURLWithPath: output).pathExtension.lowercased() == "zip",
                    !FileManager.default.fileExists(atPath: output)
                else { throw OverleafGit.Failure("Provide a new absolute .zip output path for the review package.") }
                bundle = URL(fileURLWithPath: output)
            } else {
                bundle = nil
            }
            let worker = Task.detached(priority: .utility) {
                let localPaths = try TeXFileSystem.paths(root).filter(EditorSourceRead.isTextSource)
                let paths = Set(localPaths).union(buffers.keys).sorted()
                let sources = try bundle.map { _ in try readSources(paths, root: root, buffers: buffers) }
                return (paths, sources)
            }
            let (paths, sources) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            let snapshot = try await OverleafReviewService.read(
                connection, paths: paths, main: project?.main, sources: sources ?? buffers)
            library.comments[connection.id] = snapshot.archive
            project?.overleafReview = snapshot
            if let bundle, let sources {
                let worker = Task.detached(priority: .utility) {
                    try OverleafReviewPackage.write(snapshot, sources: sources, to: bundle)
                }
                try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                return [
                    "ok": true, "output": bundle.path, "format": "bundle", "comments": snapshot.archive.threads.count,
                    "changes": snapshot.changes.count, "complete": snapshot.warning == nil,
                ]
            }
            return try snapshot.response(format: format, output: output)
        } catch { return ["ok": false, "error": error.localizedDescription] }
    }
    nonisolated private static func readSources(_ paths: [String], root: URL, buffers: [String: String]) throws -> [String: String] {
        guard paths.count <= 1000 else {
            throw OverleafGit.Failure("Read up to 1,000 text source files per review package.")
        }
        var result: [String: String] = [:]
        var count = 0
        for path in paths {
            try Task.checkCancellation()
            let value = try buffers[path] ?? EditorSourceRead.readProjectFile(path, root: root)
            count += value.utf8.count
            guard count <= 64_000_000 else {
                throw OverleafGit.Failure("Read up to 64 MB of text sources per review package.")
            }
            result[path] = value
        }
        return result
    }
}

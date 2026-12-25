import Foundation
import Darwin

@MainActor enum TeXFileCommands {
    static func root(for request: EditorBridge.Request) throws -> URL {
        guard let path = request.inputPath, path.hasPrefix("/") else {
            throw failure("Provide an absolute LaTeX project directory with --project.")
        }
        let url = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        guard url.path != "/", try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw failure("Choose an existing LaTeX project directory.")
        }
        return url
    }

    static func saved(_ request: EditorBridge.Request, validate: () throws -> Void = {}) async -> [String: Any] {
        do {
            let root = try root(for: request)
            if request.operation == "files" {
                let tree = try await Task.detached(priority: .utility) { try TeXFileSystem.snapshot(root) }.value
                guard tree.paths.contains(where: isTeX) else { throw failure("Choose a directory containing a LaTeX source file.") }
                return scoped(listing(request, files: tree.paths, folders: tree.folders), root: root)
            }
            let overleaf = OverleafLibrary.defaultDirectory.appendingPathComponent("Projects", isDirectory: true)
                .resolvingSymlinksInPath().standardizedFileURL.path
            guard !root.path.hasPrefix(overleaf + "/") else {
                throw EditorSourceMutation.Failure("overleaf_project_closed",
                    "Open this connected project with overleaf open --show before changing its files.")
            }
            try StorageFileAccess.requireWritable(root)
            let lock = try lockWrites(request, root: root)
            defer { if let lock { close(lock) } }
            let loadsMetadata = ["move", "trash"].contains(request.operation)
            let worker = Task.detached(priority: .utility) {
                if loadsMetadata { return try TeXProject.readSourceSnapshot(root) }
                let tree = try TeXFileSystem.snapshot(root)
                let sourceFiles = tree.paths.filter(OverleafSourceFiles.source)
                guard let main = sourceFiles.first(where: { ($0 as NSString).pathExtension.lowercased() == "tex" }) else {
                    throw TeXFileSystem.Failure(errorDescription: "Choose a directory containing a LaTeX source file.")
                }
                return TeXProject.SourceSnapshot(root: root, treeFiles: tree.paths, treeFolders: tree.folders,
                                                 files: sourceFiles, buffers: [:], main: main, collections: [])
            }
            let snapshot = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            try validate()
            let project = try TeXProject(root, fileCommandSnapshot: snapshot, loadFileCommandMetadata: loadsMetadata)
            let response = await handle(request, project: project, validate: validate)
            return scoped(response, root: root)
        } catch { return errorResponse(error, request: request) }
    }

    static func lockWrites(_ request: EditorBridge.Request, root: URL) throws -> Int32? {
        guard request.operation != "files", request.dryRun != true else { return nil }
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let lockError = errno
            close(descriptor)
            if lockError == EWOULDBLOCK {
                throw EditorSourceMutation.Failure("project_busy", "Another file operation is running in this project. Try again.")
            }
            throw POSIXError(POSIXErrorCode(rawValue: lockError) ?? .EIO)
        }
        return descriptor
    }

    static func handle(_ request: EditorBridge.Request, project: TeXProject,
                       validate: () throws -> Void = {}) async -> [String: Any] {
        do {
            let paths = request.paths ?? request.file.map { [$0] } ?? []
            let dryRun = request.dryRun == true
            switch request.operation {
            case "files":
                try await project.refreshFileTree()
                return listing(request, files: project.treeFiles, folders: project.treeFolders)
            case "create-file":
                guard let path = request.file, OverleafSourceFiles.validPath(path), OverleafSourceFiles.source(path) else {
                    throw EditorSourceMutation.Failure("invalid_path", "Choose a project-relative .tex, .bib, .sty or .cls path.")
                }
                let source = request.source ?? ""
                guard source.utf8.count <= EditorSourceMutation.limit else {
                    throw EditorSourceMutation.Failure("invalid_source", "Use UTF-8 source up to 4 MB.")
                }
                try validate()
                try project.createFile(at: path, source: source)
                return ["ok": true, "file": path, "sha256": SourceDigest.sha256(source),
                        "saved": !project.isDraft, "draft": project.isDraft]
            case "mkdir":
                guard let folder = request.file, OverleafSourceFiles.validPath(folder) else {
                    throw failure("Provide a new project-relative --folder.")
                }
                try validate()
                try project.createFolder(at: folder)
                return ["ok": true, "folder": folder]
            case "move":
                let folder = request.output.map { $0 == "." ? "" : $0 }
                let moves = try project.planMoves(paths, into: folder, to: request.name)
                if dryRun {
                    return ["ok": true, "dryRun": true, "moves": moves.map { ["from": $0.source, "to": $0.destination] }]
                }
                try validate()
                let batch = project.moveFiles(moves)
                var result = response(batch)
                if let destination = request.name, batch.failures.isEmpty { result["file"] = destination }
                result["message"] = project.message ?? ""
                return result
            case "trash":
                let selection = try project.planTrash(paths)
                if dryRun {
                    return ["ok": true, "dryRun": true, "files": selection, "connected": project.connected]
                }
                guard !project.buffers.contains(where: { file, source in
                    project.savedBuffers[file] != source && selection.contains { file == $0 || file.hasPrefix($0 + "/") }
                }) else {
                    throw EditorSourceMutation.Failure("unsaved_changes", "Save changes to the selected files before moving them to Trash.")
                }
                try validate()
                return response(try project.trashFiles(selection))
            case "add-files":
                let folder = request.output.flatMap { $0 == "." ? nil : $0 } ?? ""
                let urls = try importSources(paths, into: folder, root: project.root)
                if dryRun {
                    let prefix = folder.isEmpty ? "" : folder + "/"
                    return ["ok": true, "dryRun": true, "files": urls.map { prefix + $0.lastPathComponent }]
                }
                return response(await project.drop(urls, into: folder, validateDestination: validate))
            default:
                throw failure("Choose a project file command from help.")
            }
        } catch { return errorResponse(error, request: request) }
    }

    private static func listing(_ request: EditorBridge.Request, files: [String], folders: [String]) -> [String: Any] {
        guard request.inputPath != nil || request.file != nil || request.source != nil || request.length != nil || request.offset != nil else {
            return ["ok": true, "files": files, "folders": folders]
        }
        let query = request.source ?? ""
        let folder = request.file ?? "."
        let items = folders.map { (path: $0, kind: "folder") } + files.map { (path: $0, kind: "file") }
        let matches = items.filter {
            (folder == "." || $0.path.hasPrefix(folder + "/")) &&
                (query.isEmpty || $0.path.localizedStandardContains(query))
        }
        let start = min(matches.count, max(0, request.offset ?? 0))
        let page = matches.dropFirst(start).prefix(min(200, max(1, request.length ?? 30)))
        let next = start + page.count
        return ["ok": true, "items": page.map { ["path": $0.path, "kind": $0.kind] }, "total": matches.count,
                "nextOffset": next < matches.count ? next as Any : NSNull()]
    }

    private static func importSources(_ paths: [String], into folder: String, root: URL) throws -> [URL] {
        guard (1...20).contains(paths.count) else { throw failure("Choose up to 20 files or folders to add.") }
        let parent = folder.isEmpty ? root : try TeXFileSystem.url(folder, root: root)
        let destination = try parent.resourceValues(forKeys: [.isDirectoryKey, .volumeSupportsCaseSensitiveNamesKey])
        guard destination.isDirectory == true else { throw failure("Choose an existing project folder.") }
        try StorageFileAccess.requireWritable(parent)
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        var names = Set<String>()
        return try paths.map { path in
            guard path.hasPrefix("/") else { throw failure("Provide absolute paths to add.") }
            let source = URL(fileURLWithPath: path).standardizedFileURL
            let sourcePath = source.resolvingSymlinksInPath().standardizedFileURL.path
            let values = try source.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey])
            guard values.isSymbolicLink != true, sourcePath != rootPath, !sourcePath.hasPrefix(rootPath + "/"),
                  !rootPath.hasPrefix(sourcePath + "/"),
                  values.isDirectory == true || (values.isRegularFile == true && (values.fileSize ?? Int.max) <= 64 * 1024 * 1024) else {
                throw failure("Choose a folder or a file up to 64 MB outside the project: \(path)")
            }
            let name = source.lastPathComponent
            let key = destination.volumeSupportsCaseSensitiveNames == true ? name : name.lowercased()
            guard OverleafSourceFiles.validPath(name), names.insert(key).inserted,
                  !FileManager.default.fileExists(atPath: parent.appendingPathComponent(name).path) else {
                throw failure("Choose a unique, supported destination name: \(name)")
            }
            return source
        }
    }

    private static func response(_ batch: TeXProject.FileBatchResult) -> [String: Any] {
        var result: [String: Any] = ["ok": batch.failures.isEmpty, "files": batch.completed]
        if !batch.failures.isEmpty {
            result["failed"] = batch.failures
            result["error"] = "One or more file operations could not be completed."
        }
        return result
    }

    private static func scoped(_ response: [String: Any], root: URL) -> [String: Any] {
        var result = response
        result["root"] = root.path
        result["origin"] = "disk"
        return result
    }

    private static func errorResponse(_ error: Error, request: EditorBridge.Request) -> [String: Any] {
        if let sourceError = error as? EditorSourceMutation.Failure {
            return sourceError.response(file: request.file ?? "")
        }
        if request.operation == "create-file" {
            return EditorSourceMutation.Failure("create_failed", error.localizedDescription).response(file: request.file ?? "")
        }
        return ["ok": false, "error": error.localizedDescription]
    }

    private static func isTeX(_ path: String) -> Bool { (path as NSString).pathExtension.lowercased() == "tex" }

    private static func failure(_ message: String) -> TeXFileSystem.Failure { .init(errorDescription: message) }
}

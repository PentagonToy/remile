import Foundation

@MainActor
enum ShelterCommands {
    static func handle(_ request: EditorBridge.Request, home: HomeModel) async -> [String: Any] {
        await handle(request, vault: home.shelter) { home.showWorkspace(.shelter) }
    }

    static func handle(_ request: EditorBridge.Request, vault: ShelterVault,
                       show: () -> Void = {}) async -> [String: Any] {
        do {
            let root = try await vault.refreshForAutomation()
            let path = request.file ?? ""
            let parent = (path as NSString).deletingLastPathComponent
            let name = (path as NSString).lastPathComponent
            let readers = RemileWindows.shared.models.flatMap { [$0.shelter.reader, $0.reader, $0.libraryReader] } + [vault.reader]
            switch request.action {
            case "list":
                return list(vault, request: request)
            case "create":
                let filename = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let createdPath = parent.isEmpty ? filename : parent + "/" + filename
                guard validPath(path), validPath(createdPath),
                      ["md", "markdown"].contains((filename as NSString).pathExtension.lowercased()) else {
                    throw Failure("Use a new Shelter-relative .md or .markdown path.")
                }
                try await finish { vault.create(in: parent, named: filename, source: request.source ?? "", open: false, completion: $0) }
                let next = "remile shelter read --file=" + EditorCLI.shellArgument(createdPath) + " --lines 12"
                return ["ok": true, "file": createdPath, "next": next]
            case "mkdir":
                guard validPath(path) else { throw Failure("Use a new Shelter-relative folder path.") }
                try await finish { vault.createFolder(name, under: parent, completion: $0) }
                return ["ok": true, "folder": path]
            case "move", "trash":
                return try await organise(request, root: root, vault: vault, readers: readers)
            default: break
            }

            guard validPath(path) else { throw Failure("Choose a Shelter-relative path from shelter list.") }
            let note = vault.notes.first { relativePath($0) == path }
            let openNote = note.flatMap { note in
                readers.first { $0.url == note.url && ($0.dirty || $0.isComposingText?() == true) }
                    ?? readers.first { $0.url == note.url }
            }
            switch request.action {
            case "read":
                guard let note else { throw Failure("Choose a note from shelter list.") }
                let source = try source(note, relativeTo: root, reader: openNote)
                let excerpt = request.sourceExcerpt ?? .init(startLine: request.offset, lines: request.length)
                var result = try EditorSourceRead.entry(source, buffered: openNote != nil, path: path, excerpt: excerpt)
                result["ok"] = true
                result["file"] = path
                return result
            case "edit":
                guard let note else { throw Failure("Choose a note from shelter list.") }
                var edit = EditorBridge.Request(operation: "edit", file: note.url.path)
                edit.find = request.find; edit.start = request.start; edit.length = request.length
                edit.source = request.source; edit.expectedSHA256 = request.expectedSHA256; edit.dryRun = request.dryRun
                if let openNote {
                    let current = try source(note, relativeTo: root, reader: openNote)
                    return await EditorBridge.markdown(edit, reader: openNote, source: current)
                }
                let file = try EditorSourceRead.diskFile(root, file: path)
                return try EditorSourceMutation.editOnDisk(edit, file: file)
            case "open":
                guard request.show == true, let note else { throw Failure("Choose a note and add --show to open it in Shelter.") }
                try await finish { vault.open(note, completion: $0) }
                show()
                return ["ok": true, "file": path, "target": vault.reader.identity.uuidString]
            case "rename":
                guard let newName = request.name, note != nil || vault.tree.folders.contains(path) else {
                    throw Failure("Choose a file or folder from shelter list and provide --name.")
                }
                try checkOpenEdits([root.appendingPathComponent(path)], vault: vault, readers: readers)
                try await finish { completion in
                    if let note { vault.rename(note, to: newName, completion: completion) }
                    else { vault.renameFolder(path, to: newName, completion: completion) }
                }
                return ["ok": true, "file": path, "action": "rename"]
            default:
                throw Failure("Use shelter --help to choose an action.")
            }
        } catch let error as EditorSourceMutation.Failure {
            return error.response(file: request.file ?? "")
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    private static func organise(_ request: EditorBridge.Request, root: URL, vault: ShelterVault,
                                 readers: [ReadingSession]) async throws -> [String: Any] {
        let paths = request.paths ?? [request.file ?? ""]
        guard (1...200).contains(paths.count), paths.allSatisfy(validPath) else {
            throw Failure("Choose up to 200 paths from shelter list.")
        }
        let notes = Dictionary(uniqueKeysWithValues: vault.notes.map { (relativePath($0), $0) })
        let folders = Set(vault.tree.folders)
        let selection = try paths.map { path -> ShelterVault.Item in
            if let note = notes[path] { return .note(note) }
            if folders.contains(path) { return .folder(path) }
            throw Failure("This item is no longer in Shelter: \(path)")
        }
        let items = ShelterVault.topLevelItems(selection)
        let dryRun = request.dryRun == true
        let pathsToChange = try vault.checkedSources(items, root: root)
        try checkOpenEdits(pathsToChange, vault: vault, readers: readers)
        let action = request.action ?? "trash"
        let relative = pathsToChange.map { String($0.path.dropFirst(root.path.count + 1)) }
        var result: [String: Any] = ["ok": true, "action": action, "files": relative, "dryRun": dryRun]
        if relative.count == 1 { result["file"] = relative.first }
        if action == "move" {
            guard let target = request.output, target == "." || validPath(target) else {
                throw Failure("Provide --to FOLDER or --to . for the Shelter root.")
            }
            let folder = target == "." ? "" : target
            if dryRun { _ = try vault.movePlan(items, into: folder, root: root) }
            else { try await finish { vault.move(items, into: folder, completion: $0) } }
            result["destination"] = target
        } else if !dryRun {
            try await finish { vault.trash(items, completion: $0) }
        }
        return result
    }

    private static func checkOpenEdits(_ paths: [URL], vault: ShelterVault, readers: [ReadingSession]) throws {
        guard !readers.contains(where: { reader in
            guard reader !== vault.reader, reader.dirty || reader.isComposingText?() == true,
                  let open = reader.url?.resolvingSymlinksInPath().standardizedFileURL.path else { return false }
            return paths.contains { url in
                let source = url.resolvingSymlinksInPath().standardizedFileURL.path
                return open == source || open.hasPrefix(source + "/")
            }
        }) else { throw Failure("Finish editing the note in its other window first.") }
    }

    private static func list(_ vault: ShelterVault, request: EditorBridge.Request) -> [String: Any] {
        let query = request.source ?? ""
        let folder = request.file ?? "."
        let notes = vault.notes.map { relativePath($0) }
        let candidates = vault.tree.folders.map { (path: $0, kind: "folder") } + notes.map { (path: $0, kind: "note") }
        let matched = candidates.filter { item in
            (folder == "." || item.path.hasPrefix(folder + "/")) &&
                (query.isEmpty || item.path.localizedStandardContains(query))
        }
        let skip = min(matched.count, max(0, request.offset ?? 0))
        let page = matched.dropFirst(skip).prefix(min(200, max(1, request.length ?? 30)))
        return ["ok": true, "items": page.map { ["path": $0.path, "kind": $0.kind] }, "total": matched.count,
                "nextOffset": skip + page.count < matched.count ? skip + page.count as Any : NSNull()]
    }

    private static func source(_ note: ShelterNote, relativeTo root: URL, reader: ReadingSession?) throws -> String {
        if let reader, case .markdown(let source) = reader.document.content { return source }
        return try EditorSourceRead.readProjectFile(relativePath(note), root: root)
    }

    private static func relativePath(_ note: ShelterNote) -> String {
        note.folder.isEmpty ? note.url.lastPathComponent : note.folder + "/" + note.url.lastPathComponent
    }

    nonisolated static func validPath(_ value: String) -> Bool {
        !value.isEmpty && value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains(":") && $0.rangeOfCharacter(from: .controlCharacters) == nil
        }
    }

    private static func finish(_ operation: (@escaping (String?) -> Void) -> Void) async throws {
        let error = await withCheckedContinuation { continuation in
            operation { continuation.resume(returning: $0) }
        }
        if let error { throw Failure(error) }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}

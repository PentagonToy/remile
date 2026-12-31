import Foundation
import PDFKit

/// A per-user file mailbox. Operations are fixed; no arbitrary commands are evaluated.
enum EditorBridge {
    struct Request: Codable {
        var id: UUID = UUID()
        let operation: String
        var target: UUID?
        var file: String?
        var source: String?
        var expectedSHA256: String?
        var action: String?
        var name: String?
        var output: String?
        var kind: String?
        var pages: String?
        var apply: Bool?
        var scratch: Bool?
        var submissionCheck: Bool?
        var anonymousReview: Bool?
        var offset: Int?
        var start: Int?
        var length: Int?
        var zoom: Double?
        var rulers: Bool?
        var fit: Bool?
        var header: String?
        var footer: String?
        var topLine: Bool?
        var bottomLine: Bool?
        var pageNumbers: Bool?
        var columns: Int?
        var object: UUID?
        var wrap: Bool?
        var locked: Bool?
        var show: Bool?
        var find: String?
        var dryRun: Bool?
        var acknowledgeLiveSync: Bool?
        var sourceExcerpt: EditorSourceRead.Excerpt?
        var inputPath: String?
        var paths: [String]?
        var overleafFileChoices: [OverleafFileChanges.Resolution]?
        var addressesProjectPath: Bool {
            inputPath != nil && ["files", "create-file", "mkdir", "add-files", "move", "trash"].contains(operation)
        }
        var opensWindow: Bool { show == true && (operation == "open" ||
            (["overleaf", "shelter", "extensions"].contains(operation) && action == "open")) }
    }
    static let requestLimit = 5_000_000
    static var directory: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("local.remile.app/Automation") }
    static func digest(_ source: String) -> String { SourceDigest.sha256(source) }
    @MainActor static func serve(_ currentHome: @escaping @MainActor () -> HomeModel?, directory folder: URL = directory,
                                 showHome: @escaping @MainActor () -> HomeModel? = { nil }) async {
        let manager = FileManager.default
        do { try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]); try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) } catch { return }
        while !Task.isCancelled {
            do {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let changes = try DirectoryChanges(folder)
                defer { changes.cancel() }
                for await _ in changes.events {
                    guard !Task.isCancelled else { return }
                    let requests = ((try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter {
                        $0.lastPathComponent.hasSuffix(".request.json") && UUID(uuidString: String($0.lastPathComponent.dropLast(".request.json".count))) != nil
                    }
                    for file in requests {
                        guard !Task.isCancelled else { return }
                        do {
                            let attributes = try manager.attributesOfItem(atPath: file.path)
                            guard attributes[.type] as? FileAttributeType == .typeRegular, (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(), (attributes[.size] as? Int ?? Int.max) < requestLimit else { throw CocoaError(.fileReadCorruptFile) }
                            let request = try JSONDecoder().decode(Request.self, from: Data(contentsOf: file))
                            guard file.lastPathComponent == request.id.uuidString + ".request.json" else { try manager.removeItem(at: file); continue }
                            let output = folder.appendingPathComponent(request.id.uuidString + ".response.json")
                            if manager.fileExists(atPath: output.path) { try manager.removeItem(at: file); continue }
                            // A pending CLI command may need the first window to finish registering.
                            var home: HomeModel?
                            if let target = request.target {
                                home = RemileWindows.shared.models.first { $0.containsAutomationTarget(target) }
                                if home == nil, currentHome()?.containsAutomationTarget(target) == true { home = currentHome() }
                            } else { home = currentHome() }
                            if home == nil, request.target == nil, request.opensWindow {
                                home = showHome()
                            }
                            let needsHome = request.opensWindow || (!request.addressesProjectPath &&
                                !["documents", "read-id", "edit-path", "shelter", "extensions"].contains(request.operation))
                            for _ in 0..<100 where needsHome && home == nil && request.target == nil {
                                try await Task.sleep(for: .milliseconds(50)); home = currentHome()
                            }
                            guard manager.fileExists(atPath: file.path) else { continue }
                            let homes = RemileWindows.shared.models
                            let response: [String: Any]
                            if request.operation == "overleaf" { response = await OverleafCommands.handle(request, homes: homes, current: currentHome()) }
                            else if request.operation == "read-id" { response = await readByID(request, homes: homes, current: currentHome()) }
                            else if request.operation == "edit-path" {
                                response = await editPath(request, homes: homes, current: currentHome()) { manager.fileExists(atPath: file.path) }
                            }
                            else if request.addressesProjectPath {
                                response = await projectFilePath(request, current: currentHome) { manager.fileExists(atPath: file.path) }
                            }
                            else if request.operation == "documents" { response = ["ok": true, "documents": homes.flatMap(\.automationDocuments)] }
                            else if request.operation == "extensions" { response = await ExtensionCommands.handle(request, home: home) }
                            else if request.operation == "shelter", home == nil, !request.opensWindow {
                                response = await ShelterCommands.handle(request, vault: ShelterVault())
                            }
                            else if let home { response = await handle(request, home: home) }
                            else if request.target != nil { response = ["ok": false, "code": "target_not_open", "error": "The target document is no longer open. Run documents again."] }
                            else { response = ["ok": false, "code": "window_not_ready", "error": "The document window is not ready. Try again."] }
                            // A timed-out client removes its request. Do not retain a late response.
                            guard manager.fileExists(atPath: file.path) else { continue }
                            let bytes = try JSONSerialization.data(withJSONObject: response, options: [.sortedKeys])
                            try bytes.write(to: output, options: [.atomic]); try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
                            // Cover a client timing out between the check and atomic publication.
                            if !manager.fileExists(atPath: file.path) { try? manager.removeItem(at: output) }
                            try? manager.removeItem(at: file)
                        } catch is CancellationError { return }
                        catch {
                            let reply = folder.appendingPathComponent(String(file.lastPathComponent.dropLast(".request.json".count)) + ".response.json")
                            if manager.fileExists(atPath: file.path), !manager.fileExists(atPath: reply.path),
                               let bytes = try? JSONSerialization.data(withJSONObject: ["ok": false, "error": "The automation request could not be read or completed."]) {
                                try? bytes.write(to: reply, options: [.atomic])
                                try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: reply.path)
                            }
                            try? manager.removeItem(at: file)
                        }
                        await Task.yield()
                    }
                }
            } catch { return }
        }
    }

    @MainActor private static func projectFilePath(_ request: Request, current: () -> HomeModel?,
                                                   stillPending: () -> Bool) async -> [String: Any] {
        do {
            let root = try TeXFileCommands.root(for: request)
            let writes = request.operation != "files" && request.dryRun != true
            func overlaps(_ path: String) -> Bool {
                path == root.path || path.hasPrefix(root.path + "/") || root.path.hasPrefix(path + "/")
            }
            func currentProject() throws -> TeXProject? {
                guard stillPending() else {
                    throw EditorSourceMutation.Failure("request_expired", "The CLI request ended before editing.")
                }
                var models = RemileWindows.shared.models
                if let home = current(), !models.contains(where: { $0 === home }) { models.append(home) }
                let projects = models.compactMap(\.texProject)
                let exact = projects.filter { $0.root.resolvingSymlinksInPath().standardizedFileURL.path == root.path }
                guard exact.count <= 1 else {
                    throw EditorSourceMutation.Failure("multiple_open_targets", "This project is open in several windows. Use --target from documents.")
                }
                if writes {
                    let isOpening = models.contains { model in
                        model.openingDocument.map { overlaps($0.resolvingSymlinksInPath().standardizedFileURL.path) } == true
                    }
                    let otherProject = projects.contains { project in
                        project !== exact.first && overlaps(project.root.resolvingSymlinksInPath().standardizedFileURL.path)
                    }
                    guard !isOpening, !otherProject else {
                        throw EditorSourceMutation.Failure("editor_busy", "This path overlaps a project that is opening or open in another editor.")
                    }
                    if request.operation == "move" || request.operation == "trash" {
                        let requestedPaths = request.paths ?? request.file.map { [$0] } ?? []
                        let selected = try requestedPaths.map { try TeXFileSystem.url($0, root: root).resolvingSymlinksInPath().path }
                        let openFiles = models.flatMap { [$0.reader.url, $0.libraryReader.url, $0.shelter.reader.url, $0.writer?.url] }
                            .compactMap { $0?.resolvingSymlinksInPath().standardizedFileURL.path }
                        guard !openFiles.contains(where: { file in selected.contains { file == $0 || file.hasPrefix($0 + "/") } }) else {
                            throw EditorSourceMutation.Failure("file_open", "Close the selected file in its document editor before moving it.")
                        }
                    }
                }
                return exact.first
            }
            if let project = try currentProject() {
                let lock = try TeXFileCommands.lockWrites(request, root: root)
                defer { if let lock { close(lock) } }
                var result = await TeXFileCommands.handle(request, project: project) {
                    guard try currentProject() === project else {
                        throw EditorSourceMutation.Failure("editor_busy", "The project changed while preparing the operation. Run the command again.")
                    }
                }
                result["target"] = project.identity.uuidString
                result["root"] = root.path
                result["origin"] = "editor"
                return result
            }
            return await TeXFileCommands.saved(request) {
                guard try currentProject() == nil else {
                    throw EditorSourceMutation.Failure("editor_busy", "The project opened while preparing the operation. Run the command again.")
                }
            }
        } catch let error as EditorSourceMutation.Failure {
            return error.response(file: request.inputPath ?? "")
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    @MainActor private static func editPath(_ request: Request, homes: [HomeModel], current: HomeModel?,
                                           stillPending: () -> Bool) async -> [String: Any] {
        do {
            guard let path = request.inputPath, path.hasPrefix("/") else {
                throw EditorSourceMutation.Failure("invalid_arguments", "Provide an absolute source, DOCX or project path.")
            }
            let file = try EditorSourceRead.diskFile(URL(fileURLWithPath: path), file: request.file)
            var models = homes
            if let current, !models.contains(where: { $0 === current }) { models.append(current) }
            if let target = try openEditor(for: file, in: models) {
                return openFile(file, target: target.id, relative: target.relative, find: request.find)
            }
            if file.isWriter {
                let edit = try await WriterDiskCommands.prepare(request, at: file.url)
                guard stillPending() else { return ["ok": false, "error": "The CLI request ended before editing."] }
                // Loading a DOCX can yield to a window opening the same file.
                if let target = try openEditor(for: file, in: models + RemileWindows.shared.models) {
                    return openFile(file, target: target.id, relative: target.relative, find: request.find)
                }
                return try WriterDiskCommands.finish(edit, at: file.url, dryRun: request.dryRun == true)
            }
            return try EditorSourceMutation.editOnDisk(request, file: file)
        } catch let failure as EditorSourceMutation.Failure {
            return failure.response(file: request.inputPath ?? "")
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    @MainActor private static func openEditor(for file: EditorSourceRead.DiskFile, in models: [HomeModel]) throws -> (id: UUID, relative: String?)? {
        let canonical = file.url.resolvingSymlinksInPath().standardizedFileURL.path
        for model in models {
            if let opening = model.openingDocument?.resolvingSymlinksInPath().standardizedFileURL.path,
               canonical == opening || canonical.hasPrefix(opening + "/") {
                throw EditorSourceMutation.Failure("editor_busy", "This document is opening. Run documents to find its editor target.")
            }
            if let writer = model.writer, writer.url?.resolvingSymlinksInPath().standardizedFileURL.path == canonical {
                return (writer.identity, nil)
            }
            if let project = model.texProject, !file.isWriter {
                let prefix = project.root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                if canonical.hasPrefix(prefix) { return (project.identity, String(canonical.dropFirst(prefix.count))) }
            }
            let readers = [model.reader, model.libraryReader, model.shelter.reader]
            if let reader = readers.first(where: { $0.url?.resolvingSymlinksInPath().standardizedFileURL.path == canonical }) {
                return (reader.identity, nil)
            }
        }
        return nil
    }

    private static func openFile(_ file: EditorSourceRead.DiskFile, target: UUID, relative: String?, find: String?) -> [String: Any] {
        let fileOption = relative.map { " --file=" + EditorCLI.shellArgument($0) } ?? ""
        let findOption = find.map { " --find=" + EditorCLI.shellArgument($0) } ?? ""
        var result: [String: Any] = [
            "ok": false, "code": "file_open", "file": file.path, "target": target.uuidString,
            "error": "This file is open in remile. Read its editor buffer before editing.",
            "next": "remile read --target " + target.uuidString + fileOption + findOption + " --lines 12",
        ]
        result["projectFile"] = relative
        return result
    }

    @MainActor private static func readByID(_ request: Request, homes: [HomeModel], current: HomeModel?) async -> [String: Any] {
        do {
            guard let id = request.source else { throw EditorSourceRead.Failure("Provide a document ID.") }
            if OverleafProjectID.parse(id) != nil {
                var overleaf = request
                overleaf.action = "read-sources"
                return await OverleafCommands.handle(overleaf, homes: homes, current: current)
            }
            let document = try LocalDocumentIDs.resolve(id)
            var models = homes
            if let current, !models.contains(where: { $0 === current }) { models.append(current) }
            typealias Match = (project: TeXProject?, reader: ReadingSession?, target: UUID)
            let matches = models.flatMap { model -> [Match] in
                switch document.kind {
                case .latex:
                    guard let project = model.texProject, project.root.resolvingSymlinksInPath().standardizedFileURL.path == document.url.path,
                          request.target == nil || request.target == project.identity else { return [] }
                    return [(project, nil, project.identity)]
                case .markdown:
                    return [model.reader, model.libraryReader, model.shelter.reader].compactMap { reader in
                        guard case .markdown = reader.document.content,
                              reader.url?.resolvingSymlinksInPath().standardizedFileURL.path == document.url.path,
                              request.target == nil || request.target == reader.identity else { return nil }
                        return (nil, reader, reader.identity)
                    }
                }
            }
            guard request.target == nil || matches.count == 1 else {
                throw EditorSourceRead.Failure("The target is not an open session of this document. Run documents again.")
            }
            guard matches.count <= 1 else {
                throw EditorSourceRead.Failure("This document is open in several sessions. Choose --target from documents.")
            }
            let match = matches.first
            let project = match?.project
            let markdown: String?
            if case .markdown(let source) = match?.reader?.document.content { markdown = source }
            else { markdown = nil }
            let buffers = project?.buffers ?? [:], main = project?.main
            let dirty = project?.dirty ?? match?.reader?.dirty ?? false
            let target = match?.target
            var result = try await Task.detached(priority: .utility) {
                try EditorSourceRead.local(id: id, url: document.url, kind: document.kind, file: request.file,
                                           markdown: markdown, buffers: buffers, main: main, dirty: dirty,
                                           excerpt: request.sourceExcerpt)
            }.value
            if let target { result["target"] = target.uuidString }
            return result
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    @MainActor private static func handle(_ request: Request, home: HomeModel) async -> [String: Any] {
        if let target = request.target, !home.containsAutomationTarget(target) { return ["ok": false, "error": "The target document changed. Run documents again."] }
        if request.operation == "shelter" { return await ShelterCommands.handle(request, home: home) }
        if request.operation == "reference-recognise" {
            do {
                try NetworkAccess.requireOnline()
                let repository = home.references.repository
                guard let id = request.file.flatMap(UUID.init(uuidString:)), let record = try repository.records().first(where: { $0.id == id && $0.trashed == nil }), record.revision.uuidString == request.expectedSHA256 else { throw ReferenceFailure("The reference changed. Read it again before writing.") }
                guard ReferenceRecognition.eligible(record) else { throw ReferenceFailure("Add a DOI, arXiv ID or a full title first.") }
                let receipt = ReferenceRecognition.Receipt()
                let result = await ReferenceRecognition.enrich([record], repository: repository, onFailure: { await receipt.fail($0) }).first ?? record
                if let message = await receipt.failure() { throw ReferenceFailure(message) }
                home.references.load()
                return ["ok": true, "id": result.id.uuidString, "revision": result.revision.uuidString, "recognised": result.fields != record.fields || result.type != record.type]
            } catch { return ["ok": false, "error": error.localizedDescription] }
        }
        if request.operation == "diagnostics" { return RuntimeDiagnostics.snapshot(home) }
        if request.operation == "review" { return ManuscriptReviewCommands.handle(request, project: home.texProject) }
        if request.operation == "open" {
            guard request.opensWindow else { return ["ok": false, "error": "Add --show to open a document in the app."] }
            guard let path = request.file, path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { return ["ok": false, "error": "Provide an existing absolute path."] }
            home.open(URL(fileURLWithPath: path)); return ["ok": home.error == nil, "message": home.error ?? "", "opening": home.opening]
        }
        let useLibraryDocument = request.target.map { $0 == home.libraryReader.identity } ?? home.showsLibraryDocument
        let useShelter = request.target == home.shelter.reader.identity ||
            (request.target == nil && home.showsShelter && ["status", "read", "edit", "save", "export", "replace"].contains(request.operation))
        let reader = useShelter ? home.shelter.reader : useLibraryDocument ? home.libraryReader : home.reader
        let project = useLibraryDocument || useShelter ? nil : home.texProject
        if request.operation == "save", request.output != nil, project?.isDraft != true { return ["ok": false, "error": "--output is only supported for a new LaTeX draft."] }
        if !useLibraryDocument, !useShelter, let writer = home.writer, ["status", "read", "edit", "replace", "save", "export", "writer-view", "writer-page", "writer-object"].contains(request.operation) { return WriterCommands.handle(request, model: writer) }
        if request.operation == "status" {
            if useShelter { return ["ok": true, "kind": "shelter", "path": reader.url?.path ?? "",
                                     "target": reader.identity.uuidString, "dirty": reader.dirty, "busy": home.shelter.busy] }
            let target = useLibraryDocument ? reader.identity : home.automationTarget
            return ["ok": true, "projectID": useLibraryDocument ? "" : home.automationProjectID, "target": target?.uuidString ?? "", "kind": project == nil ? "document" : "latex-local", "path": project?.root.path ?? reader.url?.path ?? "", "dirty": project?.dirty ?? reader.dirty, "compiling": project?.compiling ?? false, "selected": project?.selected ?? "", "pages": project?.pdf?.pageCount ?? reader.pdfSession?.document?.pageCount ?? 0, "currentPage": project == nil ? (reader.pdfSession?.currentPage ?? 0) : 0, "errors": project?.diagnostics.filter { $0.severity == .error }.count ?? 0, "warnings": project?.diagnostics.filter { $0.severity == .warning }.count ?? 0, "historyMinutes": TeXHistory.intervalMinutes, "aiSuggestions": false, "inlineWordCompletion": EditorAssistance.isEnabled, "draft": project?.isDraft ?? false, "compileCurrent": project?.outputCurrent ?? false,
                    "compileID": project?.compileID.uuidString ?? ""]
        }
        if request.operation == "library-search" {
            do {
                guard let query = request.source else { return ["ok": false, "error": "Provide a search question or keywords."] }
                let offset = request.offset ?? 0
                let limit = request.length ?? 200
                guard (1...200).contains(limit) else { return ["ok": false, "error": "Use a search limit between 1 and 200."] }
                guard offset >= 0, offset <= Int.max - limit - 1 else { return ["ok": false, "error": "Use a non-negative search offset."] }
                let includeBibliography = SearchScope.includesBibliography
                let response = try await home.librarySearch(query, boost: request.apply != false, offset: offset, limit: limit, includeBibliography: includeBibliography)
                return ["ok": true, "engine": response.phrases.isEmpty ? "B0" : "B-guided", "expansionPhrases": response.phrases, "searchScope": includeBibliography ? "all-text" : "main-text", "offset": offset, "hasMore": response.hasMore, "nextOffset": response.hasMore ? offset + limit as Any : NSNull(), "hits": response.hits.map { hit in
                    ["path": hit.path, "page": hit.page, "excerpt": hit.excerpt, "score": hit.score, "matchQuery": hit.matchQuery ?? query] as [String: Any]
                }]
            } catch { return ["ok": false, "error": error.localizedDescription] }
        }
        if request.operation == "rendered-export" {
            do {
                guard let format = request.kind.flatMap(TeXRenderedExport.Format.init(rawValue:)) else {
                    throw TeXRenderedExport.Failure("Choose text, markdown or docx.")
                }
                let destination = try TeXRenderedExport.destination(request.output, format: format, outside: project?.root)
                let document: PDFDocument
                if let project, let file = request.file {
                    let root = project.root, main = project.main, buffers = project.buffers, configuration = TeXConfiguration.current
                    let data = try await Task.detached(priority: .utility) {
                        try TeXRenderedExport.renderProject(root: root, main: main, file: file, buffers: buffers, configuration: configuration)
                    }.value
                    guard let rendered = PDFDocument(data: data) else { throw TeXRenderedExport.Failure("Could not read the compiled PDF.") }
                    document = rendered
                } else if let project {
                    guard project.outputCurrent, let current = project.pdf else {
                        throw TeXRenderedExport.Failure("Compile the current source before exporting rendered text.")
                    }
                    document = current
                } else {
                    guard request.file == nil, let current = reader.pdfSession?.document else {
                        throw TeXRenderedExport.Failure("Open LaTeX, Overleaf or a PDF before exporting rendered text.")
                    }
                    document = current
                }
                return try TeXRenderedExport.response(document, pages: request.pages, format: format, output: destination)
            } catch { return ["ok": false, "error": error.localizedDescription] }
        }
        if request.operation == "pdf-read" {
            do {
                guard project == nil, let inspect = reader.pdfInspection else { return ["ok": false, "error": "Open a PDF in the reader first, or supply an absolute PDF path."] }
                var result = try inspect(request.start, request.source, request.output)
                result["path"] = reader.url?.path ?? ""; result["dirty"] = reader.dirty
                return result
            } catch { return ["ok": false, "error": error.localizedDescription] }
        }
        if request.operation == "comments" {
            do {
                if let root = project?.root, let project = home.overleaf.connection(for: root) {
                    guard let archive = home.overleaf.comments[project.id] else { return ["ok": false, "error": "Open Review and read this project's comments first."] }
                    return try archive.response(format: PDFCommentExport.format(named: request.kind, output: request.output), output: request.output)
                }
                guard project == nil, case .pdf = reader.document.content, let export = reader.commentsExport else { return ["ok": false, "error": "Open a PDF to read its comments."] }
                let archive = try export(), format = try PDFCommentExport.format(named: request.kind, output: request.output)
                return try PDFCommentExport.response(archive, format: format, output: request.output)
            } catch { return ["ok": false, "error": error.localizedDescription] }
        }
        if request.operation == "create-file", project == nil {
            return ["ok": false, "code": "wrong_document_type", "error": "Choose an open LaTeX project from documents."]
        }
        if project == nil, reader.url != nil, case .markdown(let source) = reader.document.content {
            return await markdown(request, reader: reader, source: source)
        }
        guard let project else { return ["ok": false, "error": "Open a local LaTeX project first."] }
        let file = request.file ?? project.selected
        switch request.operation {
        case "submission-compare":
            if request.kind != "status" {
                guard !project.compiling else { return ["ok": false, "error": "Compilation is already running."] }
                project.compareSubmission(mode: .comparison, anonymousReview: request.anonymousReview == true)
            }
            return ["ok": true, "running": project.submission.running, "sourceChanged": !project.submission.isCurrent(for: project),
                    "sourceHashes": project.submission.buffers.mapValues(digest), "results": project.submission.json,
                    "anonymousReview": project.submission.anonymousReview]
        case "logs":
            return ["ok": true, "compiling": project.compiling, "compileID": project.compileID.uuidString,
                    "compileCurrent": project.outputCurrent, "compileFailed": project.compileFailed,
                    "pdf": project.outputCurrent ? project.build?.pdf.path ?? "" : "",
                    "pages": project.outputCurrent ? project.pdf?.pageCount ?? 0 : 0,
                    "message": project.message ?? "", "log": String(project.log.suffix(min(150000, max(1, request.length ?? 150000)))), "diagnostics": project.diagnostics.map { ["id": $0.id, "severity": String(describing: $0.severity), "message": $0.message, "file": $0.file ?? "", "line": $0.line ?? 0] as [String: Any] }, "sourceHashes": project.sourceHashes]
        case "read":
            guard let source = project.buffers[file] else { return ["ok": false, "error": "No editable file at this project-relative path."] }
            if let excerpt = request.sourceExcerpt {
                return excerptResponse(source, file: file, dirty: project.dirty, excerpt: excerpt)
            }
            return ["ok": true, "file": file, "source": source, "sha256": digest(source), "dirty": project.dirty, "externalEdits": project.editRanges(in: file).map { ["start": $0.location, "length": $0.length] }, "externalEditsSessionOnly": false]
        case "select":
            guard project.buffers[file] != nil else { return ["ok": false, "error": "No editable file at this project-relative path."] }
            project.visit(file: file); return ["ok": true, "file": file]
        case "replace", "edit":
            do {
                guard let current = project.buffers[file] else {
                    throw EditorSourceMutation.Failure("file_not_found", "Choose an editable project file from files.")
                }
                let edit = try EditorSourceMutation.prepare(request, current: current)
                let dryRun = request.operation == "edit" && request.dryRun == true
                if !dryRun, edit.changed {
                    guard !project.compiling else {
                        throw EditorSourceMutation.Failure("compile_in_progress", "Wait for compilation to finish before editing.")
                    }
                    guard !project.overleafEditingLocked else {
                        throw EditorSourceMutation.Failure("editor_busy", "Finish the Overleaf review before editing.")
                    }
                    guard project.applyTool(file: file, before: current, after: edit.source, name: "CLI edit", feedback: false, reveal: false) else {
                        throw EditorSourceMutation.Failure("editor_busy", project.message ?? "Could not apply the edit.")
                    }
                    project.markExternalEdit(file: file, before: current, after: edit.source)
                }
                var response = edit.response(dryRun: dryRun)
                response["file"] = file
                return response
            } catch let error as EditorSourceMutation.Failure { return error.response(file: file) }
            catch { return EditorSourceMutation.Failure("edit_failed", error.localizedDescription).response(file: file) }
        case "save":
            if project.isDraft {
                guard let output = request.output, output.hasPrefix("/") else { return ["ok": false, "error": "Save this draft with --output /absolute/new-project-directory."] }
                let saved = project.saveDraft(to: URL(fileURLWithPath: output))
                return ["ok": saved, "draft": project.isDraft, "path": project.root.path, "message": project.message ?? ""]
            }
            guard request.output == nil else { return ["ok": false, "error": "--output is only supported when saving a new LaTeX draft."] }
            return ["ok": project.save(), "message": project.message ?? ""]
        case "compile", "submission-check":
            guard !project.compiling else { return ["ok": false, "code": "compile_in_progress", "error": "Compilation is already running."] }
            guard !project.overleafEditingLocked else { return ["ok": false, "code": "editor_busy", "error": "Finish the Overleaf review before compiling."] }
            let check = request.operation == "submission-check" || request.submissionCheck == true
            project.compile(scratch: request.scratch ?? false, submissionCheck: check)
            let missing = TeXConfiguration.current.missingTools(buffers: project.buffers, submissionCheck: check)
            guard project.compiling else {
                return ["ok": false, "compiling": false, "code": "compile_not_started",
                        "error": project.message ?? "Compilation could not start.", "submissionCheck": check, "missingTools": missing]
            }
            return ["ok": true, "compiling": true, "submissionCheck": check, "missingTools": missing,
                    "target": project.identity.uuidString, "compileID": project.compileID.uuidString]
        case "history": return ["ok": true, "revisions": project.revisions.map { ["id": $0.id.uuidString, "file": $0.file, "date": $0.date.timeIntervalSince1970, "marker": $0.marker ?? ""] }]
        case "rename":
            guard let name = request.name else { return ["ok": false, "error": "Provide --name."] }
            let renamed = request.kind == "project" ? await project.renameProjectAndWait(to: name) : project.rename(file, to: name)
            return ["ok": renamed, "message": project.message ?? ""]
        case "files", "create-file", "move", "trash", "mkdir", "add-files":
            return await TeXFileCommands.handle(request, project: project)
        case "transform":
            do {
                guard let action = request.action, let before = project.buffers[file] else { throw TeXSourceTools.Failure(errorDescription: "Provide an action and editable file.") }
                let range = request.start.map { NSRange(location: max(0, $0), length: max(0, request.length ?? 0)) }
                let edit = try TeXTools.prepare(action, project: project, file: file, range: range)
                if request.apply == true {
                    guard request.expectedSHA256 == digest(before) else { throw TeXSourceTools.Failure(errorDescription: "Source conflict. Read the current SHA-256 before applying.") }
                    let applied = project.applyTool(file: file, before: before, after: edit.source, name: edit.title, feedback: false, reveal: false)
                    if applied { project.markExternalEdit(file: file, before: before, after: edit.source) }
                    return ["ok": applied, "saved": false, "sha256": digest(project.buffers[file] ?? "")]
                }
                return ["ok": true, "file": file, "title": edit.title, "count": edit.count, "beforeSHA256": digest(before), "source": edit.source, "saved": false]
            } catch { return ["ok": false, "error": error.localizedDescription] }
        case "export":
            do {
                guard let output = request.output, output.hasPrefix("/"), !FileManager.default.fileExists(atPath: output), !URL(fileURLWithPath: output).resolvingSymlinksInPath().path.hasPrefix(project.root.resolvingSymlinksInPath().path + "/") else { throw TeXSourceTools.Failure(errorDescription: "Use a new absolute output file outside the project.") }
                let target = URL(fileURLWithPath: output), root = project.root, buffers = project.buffers
                if request.kind == "source" { guard target.pathExtension.lowercased() == "zip" else { throw TeXSourceTools.Failure(errorDescription: "Source archives use .zip.") }; try await Task.detached { try TeXSourceSnapshot.export(root: root, buffers: buffers, to: target) }.value }
                else if request.kind == "pdf", let pdf = project.build?.pdf { guard target.pathExtension.lowercased() == "pdf" else { throw TeXSourceTools.Failure(errorDescription: "PDF export uses .pdf.") }; try await Task.detached { try Data(contentsOf: pdf).write(to: target, options: .atomic) }.value }
                else { throw TeXSourceTools.Failure(errorDescription: "Choose --kind source or a successfully compiled PDF.") }
                return ["ok": true, "output": output]
            } catch { return ["ok": false, "error": error.localizedDescription] }
        default: return ["ok": false, "error": "Unknown operation."]
        }
    }
    @MainActor static func markdown(_ request: Request, reader: ReadingSession, source: String) async -> [String: Any] {
        if let file = request.file, file != reader.url?.path, file != reader.url?.lastPathComponent { return ["ok": false, "code": "file_not_found", "error": "The requested Markdown file is not open."] }
        switch request.operation {
        case "read":
            let file = reader.url?.path ?? ""
            if let excerpt = request.sourceExcerpt {
                return excerptResponse(source, file: file, dirty: reader.dirty, excerpt: excerpt)
            }
            return ["ok": true, "file": file, "source": source, "sha256": digest(source), "dirty": reader.dirty, "externalEdits": reader.externalEdits.map { ["start": $0.location, "length": $0.length] }, "externalEditsSessionOnly": false]
        case "replace", "edit":
            let file = reader.url?.path ?? ""
            do {
                let edit = try EditorSourceMutation.prepare(request, current: source)
                let dryRun = request.operation == "edit" && request.dryRun == true
                if !dryRun, edit.changed {
                    guard let apply = reader.editSource, apply(source, edit.source) else {
                        throw EditorSourceMutation.Failure("editor_busy", "Wait for the editor to be ready and read the document before retrying.")
                    }
                    if let target = request.target, reader.identity != target {
                        throw EditorSourceMutation.Failure("target_changed", "The target document changed. Read the document state before retrying.")
                    }
                    reader.markExternalEdit(before: source, after: edit.source)
                }
                return edit.response(dryRun: dryRun)
            } catch let error as EditorSourceMutation.Failure { return error.response(file: file) }
            catch { return EditorSourceMutation.Failure("edit_failed", error.localizedDescription).response(file: file) }
        case "save":
            guard !reader.isUntitled else { return ["ok": false, "error": "Choose a filename in the app, or export a source copy first."] }
            return ["ok": reader.save()]
        case "export":
            do {
                guard let output = request.output, output.hasPrefix("/"), !FileManager.default.fileExists(atPath: output) else { throw TeXSourceTools.Failure(errorDescription: "Use a new absolute output file.") }
                let target = URL(fileURLWithPath: output)
                if request.kind == "source", ["md", "markdown"].contains(target.pathExtension.lowercased()) { try Data(source.utf8).write(to: target, options: .atomic) }
                else if request.kind == "pdf", target.pathExtension.lowercased() == "pdf" {
                    let url = reader.url ?? target
                    let html = try await Task.detached { var renderer = MarkdownHTML(baseURL: url); return try renderer.document(source) }.value
                    try await MarkdownPDF.write(html, to: target)
                } else { throw TeXSourceTools.Failure(errorDescription: "Choose source (.md) or pdf (.pdf).") }
                return ["ok": true, "output": output]
            } catch { return ["ok": false, "error": error.localizedDescription] }
        default: return ["ok": false, "error": "This operation requires a local LaTeX project. Markdown supports read, edit, replace, save and export."]
        }
    }

    private static func excerptResponse(_ source: String, file: String, dirty: Bool,
                                        excerpt: EditorSourceRead.Excerpt) -> [String: Any] {
        do {
            var result = try EditorSourceRead.entry(source, buffered: true, path: file, excerpt: excerpt)
            result["ok"] = true
            result["file"] = file
            result["dirty"] = dirty
            return result
        } catch { return ["ok": false, "file": file, "error": error.localizedDescription] }
    }
}

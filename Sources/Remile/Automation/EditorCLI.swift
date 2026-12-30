import Foundation
import AppKit
import PDFKit

@MainActor enum EditorCLI {
    nonisolated static func shellArgument(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func run(_ arguments: [String]) async -> Int32 {
        let globalJSON = arguments.first == "--json"
        let arguments = globalJSON ? Array(arguments.dropFirst()) : arguments
        let command = arguments.first ?? "help"
        var options = Array(arguments.dropFirst())
        if globalJSON { options.insert("--json", at: options.firstIndex(of: "--") ?? options.endIndex) }
        var textOutput = false
        do {
            if let help = try commandHelp(command, options: options) { return help }
            let parsed = try EditorCLIArguments.parse(command: command, options: options)
            let values = parsed.values
            func option(_ key: String) -> String? { values[key] }
            let flags = parsed.flags, positionals = parsed.positionals
            let sourceExcerpt: EditorSourceRead.Excerpt? = {
                let area = EditorSourceRead.Excerpt(startLine: option("--start-line").flatMap(Int.init),
                                                   lines: option("--lines").flatMap(Int.init), find: option("--find"),
                                                   before: option("--before").flatMap(Int.init))
                return area.startLine != nil || area.lines != nil || area.find != nil ? area : nil
            }()
            textOutput = !flags.contains("--json") && ((["read", "extensions"].contains(command) && option("--format") == "text") ||
                (command == "export" && option("--kind") == "text" && option("--output") == nil))
            switch command {
            case "shelter", "extensions":
                let action = positionals.first ?? ""
                var request = EditorBridge.Request(operation: command,
                    file: option("--file") ?? option("--folder") ?? option("--id"))
                request.action = action
                if command == "shelter", ["move", "trash"].contains(action) { request.paths = parsed.files }
                request.show = flags.contains("--show")
                request.dryRun = flags.contains("--dry-run")
                request.source = option("--query") ?? option("--text") ?? option("--replace") ?? option("--vault")
                if let path = option("--source-file") { request.source = try readSource(path) }
                request.expectedSHA256 = option("--expected-sha256")
                request.find = option("--find")
                request.start = option("--start").flatMap(Int.init)
                request.length = (option("--length") ?? option("--limit") ?? option("--lines")).flatMap(Int.init)
                request.offset = (option("--offset") ?? option("--start-line")).flatMap(Int.init)
                request.name = option("--name")
                request.output = option("--to")
                request.kind = textOutput ? "text" : option("--state")
                request.acknowledgeLiveSync = flags.contains("--acknowledge-live-sync") ? true : nil
                if command == "shelter", action == "read" { request.sourceExcerpt = sourceExcerpt }
                if !request.opensWindow, !appRunning {
                    if command == "shelter" { return emit(await ShelterCommands.handle(request, vault: ShelterVault())) }
                    let response = await ExtensionCommands.handle(request)
                    return textOutput ? emitRendered(response) : emit(response)
                }
                return try await send(request, textOutput: textOutput)
            case "create-file" where !positionals.isEmpty:
                let url = URL(fileURLWithPath: positionals[0]).standardizedFileURL
                let source = try option("--source-file").map(readSource) ?? option("--text") ?? ""
                guard source.utf8.count <= EditorSourceMutation.limit else { throw Failure("Use UTF-8 source up to 4 MB.") }
                try StorageFileAccess.requireWritable(url)
                if url.pathExtension.lowercased() == "docx" {
                    guard source.utf16.count <= 200_000 else { throw Failure("Use up to 200,000 UTF-16 units for a Writer document.") }
                    NSApplication.shared.setActivationPolicy(.prohibited)
                    let model = WriterModel()
                    model.storage.setAttributedString(NSAttributedString(string: source, attributes: model.attributes))
                    let canvas = WriterCanvas(model: model)
                    model.canvas = canvas
                    let bytes = try withExtendedLifetime(canvas) { try WriterArchive.encode(model) }
                    try bytes.write(to: url, options: .withoutOverwriting)
                    return emit(["ok": true, "file": url.path, "kind": "writer"])
                }
                try Data(source.utf8).write(to: url, options: .withoutOverwriting)
                return emit(["ok": true, "file": url.path, "sha256": SourceDigest.sha256(source)])
            case "new-project":
                let root = URL(fileURLWithPath: positionals[0], isDirectory: true).standardizedFileURL
                try StorageFileAccess.requireWritable(root)
                try TeXProjectCreation.create(at: root)
                return emit(["ok": true, "root": root.path, "main": "main.tex"])
            case "edit", "create-file":
                let path = positionals.first
                let operation = path == nil ? command : "edit-path"
                var request = EditorBridge.Request(operation: operation, target: values["--target"].flatMap(UUID.init(uuidString:)),
                                                   file: values["--file"])
                request.inputPath = path ?? option("--project")
                request.expectedSHA256 = values["--expected-sha256"]
                request.start = values["--start"].flatMap(Int.init)
                request.length = values["--length"].flatMap(Int.init)
                request.find = values["--find"]
                request.dryRun = flags.contains("--dry-run") && command == "edit"
                if let path = values["--source-file"] { request.source = try readSource(path) }
                else { request.source = values[command == "edit" ? "--replace" : "--text"] }
                if let path, !appRunning {
                    let file = try EditorSourceRead.diskFile(URL(fileURLWithPath: path), file: request.file)
                    if file.isWriter {
                        NSApplication.shared.setActivationPolicy(.prohibited)
                        let edit = try await WriterDiskCommands.prepare(request, at: file.url)
                        return emit(try WriterDiskCommands.finish(edit, at: file.url, dryRun: request.dryRun == true))
                    }
                    return emit(try EditorSourceMutation.editOnDisk(request, file: file))
                }
                if option("--project") != nil { return try await projectFileCommand(request) }
                return try await send(request)
            case "version", "--version": return emit(["ok": true, "version": RemileRelease.current])
            case "export" where option("--kind").flatMap(TeXRenderedExport.Format.init(rawValue:)) != nil,
                 "read" where option("--format") == "text":
                let format = option("--kind").flatMap(TeXRenderedExport.Format.init(rawValue:)) ?? .text
                let file = option("--file"), pages = option("--pages"), output = option("--output")
                if let path = positionals.first, path.hasPrefix("/") {
                    let input = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
                    let destination = try TeXRenderedExport.destination(output, format: format)
                    let document: PDFDocument?
                    if input.pathExtension.lowercased() == "pdf", !input.hasDirectoryPath {
                        guard file == nil, option("--main") == nil else { throw Failure("Use --pages to select content in a PDF.") }
                        document = PDFDocument(url: input)
                    } else {
                        let directory = try input.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                        guard directory || input.pathExtension.lowercased() == "tex" else { throw Failure("Choose a LaTeX project, .tex file or PDF.") }
                        guard directory || (file == nil && option("--main") == nil) else {
                            throw Failure("Use the project directory with --main or --file.")
                        }
                        let root = directory ? input : input.deletingLastPathComponent()
                        let paths = try TeXFileSystem.paths(root)
                        let buffers = try sourceBuffers(in: root, paths: paths)
                        let defaultMain = buffers["main.tex"] != nil ? "main.tex" : mainCandidates(in: buffers).first ?? "main.tex"
                        let main = directory ? option("--main") ?? defaultMain : input.lastPathComponent
                        let pdf = try TeXRenderedExport.renderProject(root: root, main: main, file: file, buffers: buffers, configuration: .current)
                        document = PDFDocument(data: pdf)
                    }
                    guard let document else { throw Failure("Choose a readable PDF.") }
                    let response = try TeXRenderedExport.response(document, pages: pages, format: format, output: destination)
                    return textOutput ? emitRendered(response) : emit(response)
                }
                var request = EditorBridge.Request(operation: "rendered-export", target: option("--target").flatMap(UUID.init(uuidString:)), file: file)
                request.kind = format.rawValue; request.output = output; request.pages = pages
                return try await send(request, textOutput: textOutput)
            case "read" where option("--id") != nil:
                guard let id = option("--id") else { throw Failure("Provide a document ID.") }
                let file = option("--file"), target = option("--target").flatMap(UUID.init(uuidString:))
                var request = EditorBridge.Request(operation: "read-id", target: target, file: file, source: id)
                request.name = option("--connection")
                request.sourceExcerpt = sourceExcerpt
                if appRunning || target != nil {
                    return try await send(request)
                }
                if OverleafProjectID.parse(id) != nil {
                    return emit(try OverleafCommands.readSaved(id: id, connectionID: request.name, file: file, excerpt: sourceExcerpt))
                }
                let document = try LocalDocumentIDs.resolve(id)
                return emit(try EditorSourceRead.local(id: id, url: document.url, kind: document.kind, file: file, excerpt: sourceExcerpt))
            case "read" where !positionals.isEmpty:
                let input = URL(fileURLWithPath: positionals[0])
                if input.resolvingSymlinksInPath().pathExtension.lowercased() == "docx" { NSApplication.shared.setActivationPolicy(.prohibited) }
                return emit(try await EditorSourceRead.onDisk(input, file: option("--file"), excerpt: sourceExcerpt))
            case "resolve":
                guard let id = option("--id") else { throw Failure("Provide a local document ID.") }
                let document = try LocalDocumentIDs.resolve(id)
                return emit(["ok": true, "id": id, "kind": document.kind.rawValue, "path": document.url.path])
            case "review":
                let actions = ["--run", "--stop", "--clear", "--criteria"].filter { flags.contains($0) }
                guard actions.count <= 1 else { throw Failure("Choose one review action at a time.") }
                let path = positionals.first.flatMap { $0.hasPrefix("/") ? $0 : nil }
                if flags.contains("--criteria") { return emit(try ManuscriptReviewCommands.criteria()) }
                let format = try PDFCommentExport.format(named: option("--format"), output: option("--output"))
                if let path, actions.isEmpty {
                    return emit(try ManuscriptReviewStore.read(root: URL(fileURLWithPath: path)).response(format: format, output: option("--output")))
                }
                guard actions.isEmpty || option("--output") == nil else { throw Failure("Read or export the results after completing the review action.") }
                var request = EditorBridge.Request(operation: "review", file: option("--file"))
                request.source = path; request.action = actions.first.map { String($0.dropFirst(2)) } ?? "read"; request.kind = format.rawValue; request.output = option("--output")
                request.target = option("--target").flatMap(UUID.init(uuidString:))
                return try await send(request)
            case "overleaf":
                var request = EditorBridge.Request(operation: "overleaf", file: option("--file"))
                request.action = positionals.first; request.source = option("--id"); request.name = option("--connection"); request.kind = positionals.first == "review" ? option("--format") : option("--query"); request.output = option("--output")
                request.show = flags.contains("--show")
                request.target = option("--target").flatMap(UUID.init(uuidString:))
                if request.action == "read" { request.sourceExcerpt = sourceExcerpt }
                if request.action == "resolve-files", let path = option("--source-file") {
                    let file = URL(fileURLWithPath: path)
                    let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard info.isRegularFile == true, (info.fileSize ?? Int.max) <= 256_000 else {
                        throw Failure("Use a regular JSON file smaller than 256 KB.")
                    }
                    let data = try Data(contentsOf: file)
                    guard data.count <= 256_000 else { throw Failure("Use a JSON file smaller than 256 KB.") }
                    request.overleafFileChoices = try JSONDecoder().decode([OverleafFileChanges.Resolution].self, from: data)
                }
                return try await send(request)
            case "reference":
                if positionals.first == "recognise" {
                    var request = EditorBridge.Request(operation: "reference-recognise", file: option("--id"))
                    request.expectedSHA256 = option("--expected-revision")
                    return try await send(request)
                }
                return emit(try ReferenceCLI.response(parsed))
            case "surf":
                return emit(try await SurfCLI.response(parsed))
            case "library-search":
                let query = positionals.joined(separator: " ")
                _ = try LibraryIndex.queryTerms(query)
                var request = EditorBridge.Request(operation: "library-search")
                request.source = query; request.apply = !flags.contains("--no-boost"); request.offset = option("--offset").flatMap(Int.init)
                request.length = option("--limit").flatMap(Int.init)
                return try await send(request)
            case "pdf-regions":
                NSApplication.shared.setActivationPolicy(.prohibited)
                guard let path = positionals.first, path.hasPrefix("/"), let page = Int(option("--page") ?? "1"), page > 0 else { throw Failure("Provide a PDF path and a positive page number.") }
                return emit(try PDFRegionCommands.response(path: path, page: page, tables: flags.contains("--tables"), region: option("--region"), output: option("--output"), expectedHash: option("--expected-sha256")))
            case "pdf-read":
                let page: Int?
                if let value = option("--page") { guard let number = Int(value), number > 0 else { throw Failure("Use a positive page number.") }; page = number } else { page = nil }
                if let path = positionals.first, path.hasPrefix("/") {
                    NSApplication.shared.setActivationPolicy(.prohibited)
                    guard let document = PDFDocument(url: URL(fileURLWithPath: path)) else { throw Failure("Choose a readable PDF.") }
                    var result = try PDFInspection.read(document, page: page ?? 1, find: option("--find"), render: option("--render")); result["path"] = path
                    return emit(result)
                }
                var request = EditorBridge.Request(operation: "pdf-read"); request.start = page; request.source = option("--find"); request.output = option("--render")
                request.target = option("--target").flatMap(UUID.init(uuidString:))
                return try await send(request)
            case "comments":
                let output = option("--output"), format = try PDFCommentExport.format(named: option("--format"), output: output)
                if let path = positionals.first, path.hasPrefix("/") {
                    NSApplication.shared.setActivationPolicy(.prohibited)
                    guard let document = PDFDocument(url: URL(fileURLWithPath: path)) else { throw Failure("Choose a readable PDF.") }
                    let archive = try PDFCommentExport.capture(document, name: URL(fileURLWithPath: path).lastPathComponent)
                    return emit(try PDFCommentExport.response(archive, format: format, output: output))
                }
                var request = EditorBridge.Request(operation: "comments"); request.kind = format.rawValue; request.output = output
                request.target = option("--target").flatMap(UUID.init(uuidString:))
                return try await send(request)
            case "combine", "compress":
                guard let output = option("--output"), output.hasPrefix("/"), !FileManager.default.fileExists(atPath: output) else { throw Failure("Choose a new absolute output file.") }
                NSApplication.shared.setActivationPolicy(.prohibited)
                let target = URL(fileURLWithPath: output)
                if command == "combine" {
                    let paths = positionals
                    guard paths.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) else {
                        throw Failure("Choose existing input files.")
                    }
                    guard paths.count >= 2 else { throw Failure("Choose at least two files to combine.") }
                    let inputs = paths.map { URL(fileURLWithPath: $0) }, kind = try DocumentTools.kind(inputs)
                    guard kind == .pdf ? target.pathExtension.lowercased() == "pdf" : target.pathExtension.lowercased() == "md" else { throw Failure("Use .pdf for PDFs or .md for Markdown.") }
                    try DocumentTools.create(.combine, inputs: inputs, destination: target)
                    return emit(["ok": true, "output": output, "inputs": paths.count, "kind": kind.rawValue])
                }
                guard let path = positionals.first, path.hasPrefix("/"), URL(fileURLWithPath: path).pathExtension.lowercased() == "pdf", target.pathExtension.lowercased() == "pdf" else { throw Failure("Choose PDF input and output files.") }
                let quality: CompressionSettings.Quality
                switch option("--quality") ?? "balanced" { case "small": quality = .small; case "balanced": quality = .balanced; case "high": quality = .high; default: throw Failure("Choose small, balanced or high quality.") }
                let input = URL(fileURLWithPath: path)
                let settings = CompressionSettings(grayscale: flags.contains("--grayscale"), quality: quality)
                let result = try await PDFCompressor().prepare(input, settings: settings) { _, _ in }
                defer { DocumentConverter.discard(result.batch) }
                guard let file = result.batch.outputs.first else { throw Failure("Compression did not produce a PDF.") }
                try Data(contentsOf: file).write(to: target, options: .atomic)
                return emit(["ok": true, "output": output, "originalBytes": result.originalBytes, "outputBytes": result.outputBytes, "reduced": result.reduced])
            case "doctor": return emit(["ok": true, "binaryDirectory": TeXConfiguration.current.directory, "missingTools": TeXConfiguration.current.missingTools(buffers: [:]), "historyMinutes": TeXHistory.intervalMinutes, "installCommand": "brew install --cask mactex-no-gui"])
            case "inspect", "build":
                guard let path = positionals.first, path.hasPrefix("/") else { throw Failure("Provide an absolute project directory.") }
                let root = URL(fileURLWithPath: path), paths = try TeXFileSystem.paths(root)
                let buffers = try sourceBuffers(in: root, paths: paths)
                let mains = mainCandidates(in: buffers)
                if command == "inspect" { return emit(["ok": true, "root": root.path, "files": paths, "mainCandidates": mains, "latexmk": TeXConfiguration.current.available]) }
                guard let output = option("--output"), output.hasPrefix("/"), !FileManager.default.fileExists(atPath: output), !URL(fileURLWithPath: output).standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") else { throw Failure("Use a new absolute output directory outside the project.") }
                let main = option("--main") ?? (mains.contains("main.tex") ? "main.tex" : mains.first ?? "")
                guard buffers[main] != nil else { throw Failure("Select a valid main document.") }
                let result = try TeXCompileJob().run(root: root, main: main, buffers: buffers, configuration: .current, output: URL(fileURLWithPath: output), scratch: flags.contains("--scratch"), submissionCheck: flags.contains("--submission-check"))
                let code = emit(["ok": result.success, "pdf": result.output.path, "log": URL(fileURLWithPath: output).appendingPathComponent("compiler.log").path, "diagnostics": TeXDiagnostics.parse(result.log).map { ["severity": String(describing: $0.severity), "message": $0.message, "file": $0.file ?? "", "line": $0.line ?? 0] as [String: Any] }]); return result.success ? code : 1
            case "writer-page", "writer-object", "writer-view", "documents", "submission-compare", "open", "status", "diagnostics", "read", "select", "replace", "save", "compile", "history", "transform", "rename", "files", "move", "trash", "mkdir", "add-files", "export", "logs":
                let operation = command == "compile" && flags.contains("--submission-check") ? "submission-check" : command
                var file = option("--file")
                if command == "open" {
                    if let id = option("--id") { file = try LocalDocumentIDs.resolve(id).url.path }
                    else { file = positionals.first }
                }
                var request = EditorBridge.Request(operation: operation, file: file)
                if command == "open" { request.show = true }
                request.target = option("--target").flatMap(UUID.init(uuidString:))
                if command == "read" { request.sourceExcerpt = sourceExcerpt }
                request.zoom = option("--zoom").flatMap(Double.init); request.rulers = option("--rulers").map { $0 == "on" }; request.fit = flags.contains("--fit")
                request.header = flags.contains("--clear-header") ? "" : option("--header"); request.footer = flags.contains("--clear-footer") ? "" : option("--footer")
                request.topLine = option("--top-line").map { $0 == "on" }; request.bottomLine = option("--bottom-line").map { $0 == "on" }; request.pageNumbers = option("--page-numbers").map { $0 == "on" }
                request.columns = option("--columns").flatMap(Int.init)
                request.object = option("--id").flatMap(UUID.init(uuidString:)); request.wrap = option("--wrap").map { $0 == "on" }; request.locked = option("--lock").map { $0 == "on" }
                request.action = option("--action"); request.name = option("--name") ?? option("--to"); request.kind = option("--kind"); request.output = option("--output")
                if command == "submission-compare" {
                    if flags.contains("--status") { request.kind = "status" }
                    if flags.contains("--anonymous") { request.anonymousReview = true }
                }
                request.apply = flags.contains("--apply"); request.scratch = flags.contains("--scratch"); request.submissionCheck = flags.contains("--submission-check"); request.expectedSHA256 = option("--expected-sha256")
                request.start = option("--start").flatMap(Int.init); request.length = option("--length").flatMap(Int.init)
                switch command {
                case "move", "trash":
                    request.paths = parsed.files; request.output = option("--into"); request.dryRun = flags.contains("--dry-run")
                case "add-files":
                    request.paths = positionals; request.output = option("--into"); request.dryRun = flags.contains("--dry-run")
                case "mkdir", "files":
                    request.file = option("--folder"); request.source = option("--query")
                    request.offset = option("--offset").flatMap(Int.init); request.length = option("--limit").flatMap(Int.init)
                default: break
                }
                if let path = option("--project") {
                    request.inputPath = path
                    return try await projectFileCommand(request)
                }
                if command == "logs" { request.length = option("--tail").flatMap(Int.init) }
                if command == "replace" {
                    guard let path = option("--source-file"), path.hasPrefix("/"), let hash = option("--expected-sha256") else { throw Failure("Replace requires --source-file and --expected-sha256.") }
                    request.source = try readSource(path); request.expectedSHA256 = hash
                }
                if command == "compile", flags.contains("--wait") { return try waitForCompilation(request) }
                return try await send(request)
            default: throw Failure("Unknown command. Use --cli help.")
            }
        } catch {
            var failure: [String: Any] = ["ok": false, "error": error.localizedDescription]
            failure["code"] = error is EditorCLIArguments.Failure ? "invalid_arguments" : "operation_failed"
            if let sourceError = error as? EditorSourceMutation.Failure { failure["code"] = sourceError.code }
            if textOutput { return emitRendered(failure) }
            return emit(failure)
        }
    }
    private static let editSelection = "(--find TEXT | --start UTF16 [--length UTF16]) (--replace TEXT | --source-file /absolute/replacement) --expected-sha256 HASH [--dry-run]"
    private static let editUsage = "edit [/absolute/path | --target UUID] [--file FILE] " + editSelection
    private static let projectSelector = " [--project /absolute/project | --target UUID]"
    private static let createFileUsage = "create-file --file relative.tex [--text TEXT | --source-file /absolute/source]" + projectSelector

    private static let usages = [
        "shelter list [--folder FOLDER] [--query TEXT] [--limit N] [--offset N]",
        "shelter read --file NOTE.md [--start-line N | --find TEXT [--before N]] [--lines N]",
        "shelter edit --file NOTE.md " + editSelection,
        "shelter open --file NOTE.md --show",
        "shelter create --file NOTE.md [--text TEXT | --source-file /absolute/source]",
        "shelter mkdir --folder FOLDER",
        "shelter move --file PATH [--file PATH ...] --to FOLDER|. [--dry-run]",
        "shelter rename --file PATH --name NAME",
        "shelter trash --file PATH [--file PATH ...] [--dry-run]",
        "extensions list [--format text]",
        "extensions show --id ID [--format text]",
        "extensions set --id ID --state on|off [--acknowledge-live-sync]",
        "extensions connect --id obsidian --vault /absolute/vault",
        "extensions disconnect --id obsidian",
        "extensions open [--id ID] --show",
        "overleaf list [--query TEXT]",
        "overleaf show --id overleaf:PROJECT_ID [--connection UUID] [--target UUID]",
        "overleaf open --id overleaf:PROJECT_ID [--connection UUID] [--target UUID] [--show]",
        "overleaf read --id overleaf:PROJECT_ID --file relative.tex [--connection UUID] [--target UUID] [--start-line N | --find TEXT [--before N]] [--lines N]",
        "overleaf file-conflicts --id overleaf:PROJECT_ID [--connection UUID] [--target UUID] [--file project-relative-path]",
        "overleaf resolve-files --id overleaf:PROJECT_ID [--connection UUID] [--target UUID] --source-file /absolute/choices.json",
        "overleaf review --id overleaf:PROJECT_ID [--connection UUID] [--target UUID] [--format json|markdown|bundle] [--output /absolute/new-file]",
        "review [/absolute/project] [--run|--stop|--clear|--criteria] [--file relative.tex] [--format markdown|json] [--output /absolute/new-file] (run/clear/stop use the running app)",
        "help [COMMAND [ACTION] | --find \"task words\"]",
        "version",
        "documents",
        "diagnostics",
        "reference libraries",
        "reference storage",
        "reference list [--library UUID] [--query text] [--sort title|author|publication|year|publisher|key|type|added] [--order asc|desc] [--limit 1..200] [--offset N] [--trash]",
        "reference show --id UUID",
        "reference export [--library UUID] [--id UUID] [--output /absolute/new.bib]",
        "reference suggest (--library UUID | --libraries UUID,UUID) [--query text] [--context sentence] [--limit 1..50]",
        "reference citation --id UUID [--kind latex|markdown]",
        "reference evidence --id UUID --attachment UUID [--page N]",
        "reference passages --id UUID",
        "reference save-passage --id UUID --attachment UUID --expected-sha256 HASH --page N --start UTF16 --length UTF16",
        "reference import --library UUID --source-file /absolute/file.pdf|file.bib",
        "reference collect --library UUID --source-file /absolute/file.pdf",
        "surf search --query TITLE|DOI|ARXIV_ID",
        "surf download --query DOI|ARXIV_ID|ARTICLE_URL|PDF_URL --folder /absolute/existing-folder",
        "reference import-review [--library UUID] [--limit 1..200] [--offset N]",
        "reference keep-import --id UUID --expected-revision UUID",
        "reference merge-import --id UUID --expected-revision UUID --into UUID --expected-base-revision UUID",
        "reference recognise --id UUID --expected-revision UUID",
        "reference update --id UUID --expected-revision UUID --source-file /absolute/record.bib",
        "reference attach --id UUID --expected-revision UUID --source-file /absolute/file.pdf",
        "reference detach --id UUID --expected-revision UUID --attachment UUID",
        "reference trash --id UUID --expected-revision UUID",
        "reference restore --id UUID --expected-revision UUID",
        "reference regenerate-key --id UUID --expected-revision UUID",
        "library-search \"question or keywords\" [--no-boost] [--offset N] [--limit N]",
        "pdf-regions /absolute/document.pdf [--page N] [--tables] [--region ID --output /absolute/new.png|new.tsv|new.md --expected-sha256 HASH]",
        "pdf-read [/absolute/document.pdf] [--page N] [--find text] [--render /absolute/new.png]",
        "comments [/absolute/document.pdf] [--format markdown|json] [--output /absolute/new.md|new.json]",
        "combine /absolute/one /absolute/two --output /absolute/new.pdf|new.md",
        "compress /absolute/input.pdf --output /absolute/new.pdf [--quality small|balanced|high] [--grayscale]",
        "status",
        "writer-page [--columns 1|2] [--header text|--clear-header] [--footer text|--clear-footer] [--top-line on|off] [--bottom-line on|off] [--page-numbers on|off] [--expected-sha256 HASH] [--target UUID]",
        "writer-object --id UUID [--wrap on|off] [--lock on|off] [--expected-sha256 HASH] [--target UUID]",
        "writer-view [--zoom 0.25..2|--fit] [--rulers on|off] [--target UUID]",
        "logs [--tail characters]",
        "read [--file relative.tex] [--target UUID] [--start-line N | --find TEXT [--before N]] [--lines N]",
        "read /absolute/source-or-project [--file relative/path] [--start-line N | --find TEXT [--before N]] [--lines N]",
        "read [/absolute/project|input.tex|input.pdf] --format text [--main main.tex] [--file relative.tex] [--pages 2-4,7]",
        "read --id local:UUID|overleaf:PROJECT_ID [--file relative/path] [--connection UUID] [--target UUID] [--start-line N | --find TEXT [--before N]] [--lines N]",
        "select --file relative.tex",
        editUsage,
        createFileUsage,
        "create-file /absolute/new.md|new.docx [--text TEXT | --source-file /absolute/source]",
        "new-project /absolute/new-project",
        "replace --file relative.tex --source-file /absolute/file --expected-sha256 HASH",
        "save [--output /absolute/new-project-directory]",
        "compile [--target UUID] [--scratch] [--submission-check] [--wait]",
        "submission-compare [--anonymous | --status]",
        "history",
        "doctor",
        "transform --action strip-notes|embed-bibliography|restore-bibliography|toggle-comment|indent|outdent [--file relative.tex] [--start UTF16 --length UTF16] [--apply --expected-sha256 HASH]",
        "rename --file relative.tex --name NEW [--kind project]",
        "files [--folder FOLDER] [--query TEXT] [--limit N] [--offset N]" + projectSelector,
        "move --file PATH --to NEW_PATH [--dry-run]" + projectSelector,
        "move --file PATH [--file PATH ...] --into FOLDER|. [--dry-run]" + projectSelector,
        "trash --file PATH [--file PATH ...] [--dry-run]" + projectSelector,
        "mkdir --folder FOLDER" + projectSelector,
        "add-files /absolute/input [/absolute/more ...] [--into FOLDER|.] [--dry-run]" + projectSelector,
        "export --kind pdf|source --output /absolute/new-file",
        "export [/absolute/project|input.tex|input.pdf] --kind docx|markdown|text [--main main.tex] [--file relative.tex] [--pages 2-4,7] [--output /absolute/new-file]",
        "open (/absolute/path | --id local:UUID) --show",
        "resolve --id local:UUID",
        "inspect /absolute/project",
        "build /absolute/project --output /absolute/new-directory [--main main.tex]"
    ]

    private static func commandHelp(_ command: String, options: [String]) throws -> Int32? {
        let jsonFlags = options.filter { $0 == "--json" }
        let args = options.filter { $0 != "--json" }
        let helpCommand = command == "help" || command == "--help"
        guard helpCommand || (args.last == "--help" && !args.contains("--")) else { return nil }
        guard jsonFlags.count <= 1 else { throw EditorCLIArguments.Failure("Duplicate option: --json.") }
        if helpCommand, let option = args.first, option == "--find" || option.hasPrefix("--find=") {
            let query = option == "--find" && args.count == 2 ? args[1] :
                option.hasPrefix("--find=") && args.count == 1 ? String(option.dropFirst(7)) : ""
            let words = searchWords(query)
            guard !words.isEmpty, words.count <= 12, query.utf8.count <= 400 else {
                throw EditorCLIArguments.Failure("Use remile help --find \"a few task words\".")
            }
            let matches = findWorkflows(words)
            if command == "help" || !jsonFlags.isEmpty {
                return emit(["ok": true, "results": matches.map { workflow in
                    ["task": workflow.title, "example": workflow.example, "help": "remile " + workflow.topic + " --help"]
                }, "next": matches.isEmpty ? "Try words such as note, source, create, extensions or PDF." : "Use the help command for the action you choose."])
            }
            if matches.isEmpty { print("Try words such as note, source, create, extensions or PDF.") }
            for match in matches {
                print(match.title)
                print("  " + match.example)
                print("  remile " + match.topic + " --help")
            }
            return 0
        }
        let topic = helpCommand ? args : [command] + args.dropLast()
        guard topic.count <= 2, !topic.contains(where: { $0.hasPrefix("--") }) else {
            throw EditorCLIArguments.Failure("Use remile COMMAND --help or remile help COMMAND.")
        }
        let commandName = topic.first
        let matches = commandName.map { name in usages.filter { $0.split(separator: " ").first == Substring(name) } } ?? usages
        guard !matches.isEmpty else { throw EditorCLIArguments.Failure("Unknown help topic. Use remile --help.") }
        if let action = topic.dropFirst().first {
            guard let commandName, EditorCLIArguments.actionNames(commandName).contains(action) else {
                throw EditorCLIArguments.Failure("Unknown action. Use remile \(topic[0]) --help.")
            }
        }
        let actionPrefix = topic.joined(separator: " ")
        let specific = matches.filter { $0 == actionPrefix || $0.hasPrefix(actionPrefix + " ") }
        let lines = topic.count == 2 ? (specific.isEmpty ? [actionPrefix] : specific) : matches
        let json = !jsonFlags.isEmpty || command == "help"
        let detail = sourceHelp(commandName)
        if json {
            var result: [String: Any] = detail ?? ["ok": true, "usage": "remile COMMAND [options]"]
            result["commands"] = lines
            if let commandName {
                result["actions"] = EditorCLIArguments.actionNames(commandName)
                result["options"] = EditorCLIArguments.helpOptions(commandName, action: topic.dropFirst().first)
            }
            return emit(result)
        }
        if commandName == nil {
            print("remile COMMAND [options]")
            print("Find a command with remile --help --find \"edit note\". Use COMMAND --help for details or remile help for JSON.")
            print("Commands")
            for name in EditorCLIArguments.commands.sorted() { print("  " + name) }
        } else {
            for match in lines { print("  remile " + match) }
        }
        if let commandName {
            let actions = EditorCLIArguments.actionNames(commandName)
            if !actions.isEmpty { print("Actions  " + actions.joined(separator: ", ")) }
            let options = EditorCLIArguments.helpOptions(commandName, action: topic.dropFirst().first)
            if !options.isEmpty { print("Options  " + options.joined(separator: ", ")) }
        }
        for key in ["description", "next"] {
            if let value = detail?[key] as? String { print(value) }
        }
        return 0
    }

    private struct Workflow {
        let title: String
        let topic: String
        let example: String
        let keywords: String
    }

    private static let workflows: [Workflow] = [
        .init(title: "Find a Shelter note", topic: "shelter list", example: "remile shelter list --query methods", keywords: "search vault notes files folder"),
        .init(title: "Read a passage from a note", topic: "shelter read", example: "remile shelter read --file Notes.md --find Methods --lines 12", keywords: "shelter markdown source text section excerpt"),
        .init(title: "Edit a Shelter note", topic: "shelter edit", example: "remile shelter edit --file Notes.md --find Draft --replace Revised --expected-sha256 HASH --dry-run", keywords: "markdown update replace change patch source text vault"),
        .init(title: "Create a Shelter note", topic: "shelter create", example: "remile shelter create --file Notes.md --text \"Draft\"", keywords: "markdown add new file folder vault"),
        .init(title: "Create a folder in Shelter", topic: "shelter mkdir", example: "remile shelter mkdir --folder Papers", keywords: "vault new directory organise"),
        .init(title: "Open a Shelter note in remile", topic: "shelter open", example: "remile shelter open --file Notes.md --show", keywords: "markdown display GUI vault"),
        .init(title: "Read part of an open editor", topic: "read", example: "remile read --file main.tex --find Methods --lines 12", keywords: "latex overleaf markdown writer source excerpt text section editor"),
        .init(title: "Edit an open source file", topic: "edit", example: "remile edit --target UUID --file main.tex --find Draft --replace Revised --expected-sha256 HASH --dry-run", keywords: "latex overleaf markdown update change patch editor source text"),
        .init(title: "Edit a saved file by path", topic: "edit", example: "remile edit /absolute/notes.md --find Draft --replace Revised --expected-sha256 HASH --dry-run", keywords: "offline closed markdown latex tex replace source text"),
        .init(title: "Read a saved DOCX", topic: "read", example: "remile read /absolute/draft.docx --find Methods --lines 8", keywords: "writer word offline closed excerpt"),
        .init(title: "Edit a saved DOCX", topic: "edit", example: "remile edit /absolute/draft.docx --find Draft --replace Revised --expected-sha256 HASH --dry-run", keywords: "writer word offline closed rich text"),
        .init(title: "Edit a Writer document", topic: "edit", example: "remile edit --target UUID --find Draft --replace Revised --expected-sha256 HASH --dry-run", keywords: "docx rich text editing update change"),
        .init(title: "Add a source file to a project", topic: "create-file", example: "remile create-file --file sections/methods.tex --text \"Draft\"", keywords: "create new files latex overleaf bibliography editor"),
        .init(title: "Add figures or folders to a LaTeX project", topic: "add-files", example: "remile add-files /absolute/figure.pdf --into figures", keywords: "import upload insert pdf asset overleaf"),
        .init(title: "Add files to a saved LaTeX project", topic: "add-files", example: "remile add-files /absolute/figure.pdf --project /absolute/manuscript --into figures --dry-run", keywords: "closed offline local directory figures assets import"),
        .init(title: "List files in a saved LaTeX project", topic: "files", example: "remile files --project /absolute/manuscript --query methods --limit 10", keywords: "find directory paths closed offline"),
        .init(title: "Move project files into a folder", topic: "move", example: "remile move --file draft.tex --file figure.pdf --into Archive --dry-run", keywords: "organise batch latex overleaf rename"),
        .init(title: "Move several Shelter notes", topic: "shelter move", example: "remile shelter move --file One.md --file Two.md --to Papers --dry-run", keywords: "batch folder organise move note"),
        .init(title: "Move project files to Trash", topic: "trash", example: "remile trash --file draft.tex --dry-run", keywords: "delete remove batch latex overleaf"),
        .init(title: "Create a local Markdown file", topic: "create-file", example: "remile create-file /absolute/notes.md --text \"Draft\"", keywords: "add new note text source disk"),
        .init(title: "Create a Writer document", topic: "create-file", example: "remile create-file /absolute/draft.docx --text \"Draft\"", keywords: "new add docx"),
        .init(title: "Create a LaTeX project", topic: "new-project", example: "remile new-project /absolute/manuscript", keywords: "new add latex folder draft template tex"),
        .init(title: "Manage extensions", topic: "extensions list", example: "remile extensions list", keywords: "enable disable connect plugins zotero obsidian copilot remarkable overleaf configuration status"),
        .init(title: "Turn off GitHub Copilot", topic: "extensions set", example: "remile extensions set --id copilot --state off", keywords: "disable extension completions stop"),
        .init(title: "Turn on configured GitHub Copilot", topic: "extensions set", example: "remile extensions set --id copilot --state on", keywords: "enable reactivate resume extension completions"),
        .init(title: "Find research in Surf", topic: "surf search", example: "remile surf search --query 'turbulent combustion'", keywords: "research paper title arxiv doi preprint publication surf"),
        .init(title: "Download a public PDF", topic: "surf download", example: "remile surf download --query arXiv:2508.14085 --folder /absolute/papers", keywords: "surf paper open access download pdf save arxiv doi"),
        .init(title: "Review imported references", topic: "reference import-review", example: "remile reference import-review", keywords: "pdf papers missing metadata year duplicate imports reference queue"),
        .init(title: "Review Overleaf file conflicts", topic: "overleaf file-conflicts", example: "remile overleaf file-conflicts --id overleaf:PROJECT_ID", keywords: "sync review conflicting local remote attachment copies"),
        .init(title: "Check how to enable Overleaf live sync", topic: "extensions show", example: "remile extensions show --id overleaf-live-sync --format text", keywords: "activate experimental connection acknowledge extension"),
        .init(title: "Open GitHub Copilot settings", topic: "extensions open", example: "remile extensions open --id copilot --show", keywords: "AI enable sign in connect configure provider"),
        .init(title: "Connect an Obsidian vault", topic: "extensions connect", example: "remile extensions connect --id obsidian --vault /absolute/vault", keywords: "link Shelter notes folder extension"),
        .init(title: "Read a PDF page", topic: "pdf-read", example: "remile pdf-read /absolute/paper.pdf --page 4", keywords: "extract text find paper document page"),
        .init(title: "Find a reference", topic: "reference list", example: "remile reference list --query methods --limit 10", keywords: "search library bibliography citation paper"),
        .init(title: "Build a LaTeX project", topic: "compile", example: "remile compile --target UUID --wait", keywords: "render pdf overleaf tex output errors diagnostics"),
    ]

    private static func searchWords(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
            .subtracting(["a", "an", "the", "how", "to", "my", "in", "on", "from", "with", "of"])
    }

    private static func findWorkflows(_ words: Set<String>) -> [Workflow] {
        let ranked: [(index: Int, workflow: Workflow, score: Int)] = workflows.enumerated().map { index, workflow in
            let title = searchWords(workflow.title + " " + workflow.topic)
            let terms = searchWords(workflow.example + " " + workflow.keywords)
            let matches = words.intersection(title.union(terms)).count
            return (index: index, workflow: workflow, score: 3 * matches + words.intersection(title).count)
        }
        let relevant = ranked.filter { $0.score > 0 }
        let candidates = relevant.sorted {
            $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score
        }
        return candidates.prefix(5).map { $0.workflow }
    }

    private static func sourceHelp(_ command: String?) -> [String: Any]? {
        switch command {
        case "edit":
            return ["ok": true, "usage": "remile " + editUsage,
                    "description": "Read the current SHA-256 first. Edit one unique literal match or a UTF-16 range. Use an absolute path for a saved text file or DOCX, or --target for an editor buffer. Preview the change with --dry-run.",
                    "next": "Path edits save the file. Use save for an editor buffer or compile to check a LaTeX project."]
        case "create-file":
            return ["ok": true, "usage": "remile " + createFileUsage,
                    "standalone": "remile create-file /absolute/new.md|new.docx [--text TEXT | --source-file /absolute/source]",
                    "description": "Create a source in a LaTeX project, a local text file or a Writer DOCX. Existing files are protected. Pass --text for inline UTF-8 or --source-file for longer contents."]
        case "files", "mkdir":
            return ["ok": true, "description": "Use --project with an absolute LaTeX directory or --target with an open editor ID.",
                    "next": "Use files --project /absolute/project --limit 15 to find project-relative paths."]
        case "new-project":
            return ["ok": true, "usage": "remile new-project /absolute/new-project",
                    "description": "Create a new folder with the same main.tex template as the app.",
                    "next": "Use remile open /absolute/new-project --show to open the project."]
        case "move":
            return ["ok": true, "usage": "remile move --file PATH --into FOLDER" + projectSelector,
                    "description": "Repeat --file to move several items into an existing folder. Use --to NEW_PATH to move or rename one item.",
                    "next": "Use files to find paths and --dry-run to check the destination."]
        case "trash":
            return ["ok": true, "usage": "remile trash --file PATH [--file PATH ...] [--dry-run]" + projectSelector,
                    "description": "Move selected files or folders to the macOS Trash. Changes in a connected project can sync to Overleaf.",
                    "next": "Preview the selection with --dry-run."]
        case "add-files":
            return ["ok": true, "usage": "remile add-files /absolute/input [/absolute/more ...] [--into FOLDER] [--dry-run]" + projectSelector,
                    "description": "Copy up to 20 files or folders into a LaTeX project. Existing names are protected.",
                    "next": "Use mkdir to create a folder, --dry-run to check destination names and files to inspect the result."]
        case "shelter":
            return ["ok": true, "usage": "remile shelter ACTION [options]",
                    "description": "List vault-relative paths, read a note by line range and use its SHA-256 to edit. Add --show to open a note in the app.",
                    "next": "Run shelter list. Use shelter read --help for line ranges or shelter edit --help to preview a change."]
        case "extensions":
            return ["ok": true, "usage": "remile extensions ACTION [options]",
                    "description": "Inspect and manage extensions. Use --format text to read a list or details in the terminal.",
                    "next": "Run extensions show --id ID for available commands and activation requirements. Provider sign-in takes place in the app."]
        default: return nil
        }
    }

    private static func readSource(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: path)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw EditorSourceMutation.Failure("invalid_source", "Choose a readable UTF-8 text file.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: EditorSourceMutation.limit + 1) ?? Data()
        guard bytes.count <= EditorSourceMutation.limit, let source = String(data: bytes, encoding: .utf8) else {
            throw EditorSourceMutation.Failure("invalid_source", "Use UTF-8 source up to 4 MB.")
        }
        return source
    }

    private static func sourceBuffers(in root: URL, paths: [String]) throws -> [String: String] {
        var buffers: [String: String] = [:]
        for file in paths where ["tex", "bib", "sty", "cls"].contains((file as NSString).pathExtension.lowercased()) {
            let bytes = try Data(contentsOf: root.appendingPathComponent(file))
            guard bytes.count <= 4_000_000, let source = String(data: bytes, encoding: .utf8) else {
                throw Failure("Source is too large or is not UTF-8.")
            }
            buffers[file] = source
        }
        return buffers
    }

    private static func mainCandidates(in buffers: [String: String]) -> [String] {
        buffers.keys.filter { buffers[$0]?.contains("\\documentclass") == true }.sorted()
    }

    private static func waitForCompilation(_ request: EditorBridge.Request) throws -> Int32 {
        let started = try exchange(request)
        guard started["ok"] as? Bool == true else { return emit(started) }
        guard let target = (started["target"] as? String).flatMap(UUID.init(uuidString:)),
              let id = started["compileID"] as? String else {
            throw EditorSourceMutation.Failure("invalid_response", "The app did not return a build identifier. Check logs before compiling again.")
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(TeXConfiguration.current.timeLimitSeconds + 15))
        func verifyBuild(_ result: [String: Any]) throws {
            guard result["compileID"] as? String == id else {
                throw EditorSourceMutation.Failure("compile_superseded", "The original build was superseded. Run logs to check the latest build.")
            }
        }
        while ContinuousClock.now < deadline {
            let status = try exchange(.init(operation: "status", target: target))
            guard status["ok"] as? Bool == true else { return emit(status) }
            try verifyBuild(status)
            if status["compiling"] as? Bool == false {
                var result = try exchange(.init(operation: "logs", target: target, length: 4000))
                guard result["ok"] as? Bool == true else { return emit(result) }
                try verifyBuild(result)
                result["target"] = target.uuidString
                if result["compileFailed"] as? Bool != false {
                    result["ok"] = false
                    result["code"] = "compile_failed"
                    result["error"] = "Compilation failed. See diagnostics and logs."
                } else if result["compileCurrent"] as? Bool != true {
                    result["ok"] = false
                    result["code"] = "compile_not_current"
                    result["error"] = "The build stopped or the source changed. Check status and logs."
                }
                return emit(result)
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw EditorSourceMutation.Failure("compile_wait_timeout", "The wait ended before remile confirmed a result. Check status or logs before starting another build.")
    }

    private static func send(_ request: EditorBridge.Request, textOutput: Bool = false) async throws -> Int32 {
        if request.opensWindow, !appRunning {
            let application = Bundle.main.bundleIdentifier == AppInstallation.identifier ? Bundle.main.bundleURL :
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: AppInstallation.identifier)
            guard let application else { throw appUnavailable }
            let opened = try await NSWorkspace.shared.openApplication(at: application, configuration: .init())
            for _ in 0..<100 {
                guard !opened.isTerminated else { throw appUnavailable }
                if FileManager.default.fileExists(atPath: EditorBridge.directory.path) { break }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        let response = try exchange(request)
        return textOutput ? emitRendered(response) : emit(response)
    }

    private static func projectFileCommand(_ request: EditorBridge.Request) async throws -> Int32 {
        if appRunning { return try await send(request) }
        return emit(await TeXFileCommands.saved(request) {
            if appRunning {
                throw EditorSourceMutation.Failure("editor_busy", "remile started while preparing the operation. Run the command again.")
            }
        })
    }

    private static func exchange(_ request: EditorBridge.Request) throws -> [String: Any] {
        let folder = EditorBridge.directory
        guard FileManager.default.fileExists(atPath: folder.path) else {
            throw EditorSourceMutation.Failure("app_unavailable", "Start remile. before using commands for open documents.")
        }
        let input = folder.appendingPathComponent(request.id.uuidString + ".request.json")
        let output = folder.appendingPathComponent(request.id.uuidString + ".response.json")
        defer { try? FileManager.default.removeItem(at: input); try? FileManager.default.removeItem(at: output) }
        let bytes = try JSONEncoder().encode(request)
        guard bytes.count < EditorBridge.requestLimit else { throw EditorSourceMutation.Failure("request_too_large", "The encoded request is too large. Send a smaller edit.") }
        try bytes.write(to: input, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: input.path)
        let waitsForProjectRename = request.operation == "rename" && request.kind == "project"
        let timeout: TimeInterval = request.operation == "rendered-export" && request.file != nil ? TeXConfiguration.current.timeLimitSeconds + 15 :
            (request.operation == "overleaf" && ["review", "file-conflicts", "resolve-files"].contains(request.action ?? ""))
                || request.operation == "add-files" ? 120 :
            waitsForProjectRename || ["library-search", "reference-recognise"].contains(request.operation) ? 60 : 10
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: output.path) {
                guard let response = try? JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any],
                      response["ok"] is Bool else {
                    throw EditorSourceMutation.Failure("invalid_response", "The app returned an unreadable response. Check document state before retrying.")
                }
                return response
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw EditorSourceMutation.Failure("request_timeout", "The app did not respond. Close modal dialogues and check the document state before retrying.")
    }

    private static var appRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: AppInstallation.identifier)
            .contains { !$0.isTerminated && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    }

    private static let appUnavailable = EditorSourceMutation.Failure(
        "app_unavailable", "Could not start remile. Check that the app is installed and opens from Applications."
    )
    private struct Failure: LocalizedError { let errorDescription: String?; init(_ message: String) { errorDescription = message } }
    private static func emitRendered(_ response: [String: Any]) -> Int32 {
        if response["ok"] as? Bool == true, let text = response["text"] as? String {
            FileHandle.standardOutput.write(Data((text + "\n").utf8))
            return 0
        }
        if let message = response["error"] as? String {
            FileHandle.standardError.write(Data((message + "\n").utf8))
            return 1
        }
        return emit(response)
    }

    private static func emit(_ value: [String: Any]) -> Int32 {
        let bytes = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data("{}".utf8)
        FileHandle.standardOutput.write(bytes); FileHandle.standardOutput.write(Data("\n".utf8)); return value["ok"] as? Bool == false ? 1 : 0
    }
}

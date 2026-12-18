import Foundation
import AppKit
import PDFKit

@MainActor enum EditorCLI {
    static func run(_ arguments: [String]) -> Int32 {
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
            textOutput = !flags.contains("--json") && ((command == "read" && option("--format") == "text") ||
                (command == "export" && option("--kind") == "text" && option("--output") == nil))
            switch command {
            case "edit", "create-file":
                var request = EditorBridge.Request(operation: command, target: values["--target"].flatMap(UUID.init(uuidString:)),
                                                   file: values["--file"])
                request.expectedSHA256 = values["--expected-sha256"]
                request.start = values["--start"].flatMap(Int.init)
                request.length = values["--length"].flatMap(Int.init)
                request.find = values["--find"]
                request.dryRun = flags.contains("--dry-run") && command == "edit"
                if let path = values["--source-file"] { request.source = try readSource(path) }
                else { request.source = values[command == "edit" ? "--replace" : "--text"] }
                return try send(request)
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
                return try send(request, textOutput: textOutput)
            case "read" where option("--id") != nil:
                guard let id = option("--id") else { throw Failure("Provide a document ID.") }
                let file = option("--file"), target = option("--target").flatMap(UUID.init(uuidString:))
                var request = EditorBridge.Request(operation: "read-id", target: target, file: file, source: id)
                request.name = option("--connection")
                let appRunning = NSRunningApplication.runningApplications(withBundleIdentifier: "local.remile.app")
                    .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
                if appRunning || target != nil {
                    return try send(request)
                }
                if OverleafProjectID.parse(id) != nil {
                    return emit(try OverleafCommands.readSaved(id: id, connectionID: request.name, file: file))
                }
                let document = try LocalDocumentIDs.resolve(id)
                return emit(try EditorSourceRead.local(id: id, url: document.url, kind: document.kind, file: file))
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
                return try send(request)
            case "overleaf":
                var request = EditorBridge.Request(operation: "overleaf", file: option("--file"))
                request.action = positionals.first; request.source = option("--id"); request.name = option("--connection"); request.kind = positionals.first == "review" ? option("--format") : option("--query"); request.output = option("--output")
                request.show = flags.contains("--show")
                request.target = option("--target").flatMap(UUID.init(uuidString:))
                return try send(request)
            case "reference":
                if positionals.first == "recognise" {
                    var request = EditorBridge.Request(operation: "reference-recognise", file: option("--id"))
                    request.expectedSHA256 = option("--expected-revision")
                    return try send(request)
                }
                return emit(try ReferenceCLI.response(parsed))
            case "library-search":
                let query = positionals.joined(separator: " ")
                _ = try LibraryIndex.queryTerms(query)
                var request = EditorBridge.Request(operation: "library-search")
                request.source = query; request.apply = !flags.contains("--no-boost"); request.offset = option("--offset").flatMap(Int.init)
                return try send(request)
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
                return try send(request)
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
                return try send(request)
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
                let reply = CompressionReply(), input = URL(fileURLWithPath: path), settings = CompressionSettings(grayscale: flags.contains("--grayscale"), quality: quality)
                Task.detached {
                    do { reply.set(.success(try await PDFCompressor().prepare(input, settings: settings) { _, _ in })) }
                    catch { reply.set(.failure(error)) }
                }
                while reply.value == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
                let result = try reply.value!.get(); defer { DocumentConverter.discard(result.batch) }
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
            case "writer-page", "writer-object", "writer-view", "documents", "submission-compare", "open", "status", "diagnostics", "read", "select", "replace", "save", "compile", "history", "transform", "rename", "files", "move", "export", "logs":
                let operation = command == "compile" && flags.contains("--submission-check") ? "submission-check" : command
                var file = option("--file")
                if command == "open" {
                    if let id = option("--id") { file = try LocalDocumentIDs.resolve(id).url.path }
                    else { file = positionals.first }
                }
                var request = EditorBridge.Request(operation: operation, file: file)
                if command == "open" { request.show = true }
                request.target = option("--target").flatMap(UUID.init(uuidString:))
                request.zoom = option("--zoom").flatMap(Double.init); request.rulers = option("--rulers").map { $0 == "on" }; request.fit = flags.contains("--fit")
                request.header = flags.contains("--clear-header") ? "" : option("--header"); request.footer = flags.contains("--clear-footer") ? "" : option("--footer")
                request.topLine = option("--top-line").map { $0 == "on" }; request.bottomLine = option("--bottom-line").map { $0 == "on" }; request.pageNumbers = option("--page-numbers").map { $0 == "on" }
                request.columns = option("--columns").flatMap(Int.init)
                request.object = option("--id").flatMap(UUID.init(uuidString:)); request.wrap = option("--wrap").map { $0 == "on" }; request.locked = option("--lock").map { $0 == "on" }
                request.action = option("--action"); request.name = option("--name") ?? option("--to"); request.kind = option("--kind"); request.output = option("--output")
                if command == "submission-compare", flags.contains("--status") { request.kind = "status" }
                request.apply = flags.contains("--apply"); request.scratch = flags.contains("--scratch"); request.submissionCheck = flags.contains("--submission-check"); request.expectedSHA256 = option("--expected-sha256")
                request.start = option("--start").flatMap(Int.init); request.length = option("--length").flatMap(Int.init)
                if command == "logs" { request.length = option("--tail").flatMap(Int.init) }
                if command == "replace" {
                    guard let path = option("--source-file"), path.hasPrefix("/"), let hash = option("--expected-sha256") else { throw Failure("Replace requires --source-file and --expected-sha256.") }
                    request.source = try readSource(path); request.expectedSHA256 = hash
                }
                if command == "compile", flags.contains("--wait") { return try waitForCompilation(request) }
                return try send(request)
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
    private static let editUsage = "edit [--target UUID] [--file FILE] (--find TEXT | --start UTF16 [--length UTF16]) --replace TEXT --expected-sha256 HASH [--dry-run]"
    private static let createFileUsage = "create-file [--target UUID] --file relative.tex [--text TEXT | --source-file /absolute/source]"

    private static let usages = [
        "overleaf list [--query TEXT] | show|open|read|review --id overleaf:PROJECT_ID [--connection UUID] [--target UUID] [--show with open] [--file relative.tex] [--format json|markdown|bundle] [--output /absolute/new-file]",
        "review [/absolute/project] [--run|--stop|--clear|--criteria] [--file relative.tex] [--format markdown|json] [--output /absolute/new-file] (run/clear/stop use the running app)",
        "help [COMMAND [ACTION]]",
        "version",
        "documents",
        "diagnostics",
        "reference recognise --id UUID --expected-revision UUID | storage | passages --id UUID | save-passage --id UUID --attachment UUID --expected-sha256 HASH --page N --start UTF16 --length UTF16 | evidence --id UUID --attachment UUID [--page N] | suggest (--library UUID | --libraries UUID,UUID) [--query text] [--context sentence] [--limit 1..50] | citation --id UUID [--kind latex|markdown] | libraries | list [--library UUID] [--query text] [--sort title|author|publication|year|publisher|key|type|added] [--order asc|desc] [--limit 1..200] [--offset N] [--trash] | show --id UUID | export [--library UUID] [--id UUID] [--output /absolute/new.bib] | import --library UUID --source-file /absolute/file.pdf|file.bib | collect --library UUID --source-file /absolute/file.pdf | update|attach --id UUID --expected-revision UUID --source-file /absolute/file | detach --id UUID --expected-revision UUID --attachment UUID | trash|restore|regenerate-key --id UUID --expected-revision UUID",
        "library-search \"question or keywords\" [--no-boost] [--offset N]",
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
        "read [--file relative.tex]",
        "read [/absolute/project|input.tex|input.pdf] --format text [--main main.tex] [--file relative.tex] [--pages 2-4,7]",
        "read --id local:UUID|overleaf:PROJECT_ID [--file relative/path] [--connection UUID] [--target UUID]",
        "select --file relative.tex",
        editUsage,
        createFileUsage,
        "replace --file relative.tex --source-file /absolute/file --expected-sha256 HASH",
        "save [--output /absolute/new-project-directory]",
        "compile [--target UUID] [--scratch] [--submission-check] [--wait]",
        "submission-compare [--status]",
        "history",
        "doctor",
        "transform --action strip-notes|embed-bibliography|restore-bibliography|toggle-comment|indent|outdent [--file relative.tex] [--start UTF16 --length UTF16] [--apply --expected-sha256 HASH]",
        "rename --file relative.tex --name NEW [--kind project]",
        "files [--target UUID]",
        "move --file relative-path --to relative-path [--target UUID]",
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
        let lines = topic.count == 2 ? [topic.joined(separator: " ")] : matches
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
            print("Start with documents, read, edit and compile. Use COMMAND --help for details or remile help for JSON.")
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

    private static func sourceHelp(_ command: String?) -> [String: Any]? {
        switch command {
        case "edit":
            return ["ok": true, "usage": "remile " + editUsage,
                    "description": "Read the current SHA-256 first. Edit one unique literal match or a UTF-16 range. Use an empty replacement to delete and --dry-run to preview without editing.",
                    "next": "Use save to write the buffer or compile to check the project."]
        case "create-file":
            return ["ok": true, "usage": "remile " + createFileUsage,
                    "description": "Create a new source in an existing LaTeX project folder. Existing files are protected. Pass --text for inline UTF-8 or --source-file for longer contents."]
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

    private static func send(_ request: EditorBridge.Request, textOutput: Bool = false) throws -> Int32 {
        let response = try exchange(request)
        return textOutput ? emitRendered(response) : emit(response)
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
            request.operation == "overleaf" && request.action == "review" ? 120 :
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

    private final class CompressionReply: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<PDFCompressor.Result, Error>?
        var value: Result<PDFCompressor.Result, Error>? { lock.lock(); defer { lock.unlock() }; return result }
        func set(_ value: Result<PDFCompressor.Result, Error>) { lock.lock(); result = value; lock.unlock() }
    }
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

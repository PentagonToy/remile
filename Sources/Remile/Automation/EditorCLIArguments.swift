import Foundation

/// Validate the command before file access or dispatch to the active editor.
enum EditorCLIArguments {
    struct Rule {
        var values: Set<String> = []
        var flags: Set<String> = []
        var paths: ClosedRange<Int> = 0...0
    }

    struct Parsed {
        let values: [String: String]
        let flags: Set<String>
        let positionals: [String]
        let files: [String]
    }

    private static let excerptOptions: Set<String> = ["--start-line", "--lines", "--find", "--before"]

    private static let rules: [String: Rule] = [
        "shelter": Rule(values: ["--file", "--folder", "--query", "--limit", "--offset", "--start-line", "--lines",
                                 "--text", "--source-file", "--find", "--before", "--start", "--length", "--replace", "--expected-sha256",
                                 "--to", "--name"], flags: ["--show", "--dry-run"], paths: 1...1),
        "extensions": Rule(values: ["--id", "--state", "--vault", "--format"],
                           flags: ["--show", "--acknowledge-live-sync"], paths: 1...1),
        "overleaf": Rule(values: excerptOptions.union(["--id", "--connection", "--file", "--query", "--target", "--format", "--output", "--source-file"]), flags: ["--show"], paths: 1...1),
        "help": Rule(), "--help": Rule(), "version": Rule(), "--version": Rule(),
        "documents": Rule(), "doctor": Rule(), "status": Rule(), "diagnostics": Rule(), "save": Rule(values: ["--output"]), "history": Rule(),
        "read": Rule(values: excerptOptions.union(["--id", "--connection", "--file", "--format", "--pages", "--main"]), paths: 0...1), "select": Rule(values: ["--file"]),
        "writer-page": Rule(values: ["--header", "--footer", "--top-line", "--bottom-line", "--page-numbers", "--columns", "--expected-sha256", "--target"], flags: ["--clear-header", "--clear-footer"]),
        "writer-object": Rule(values: ["--id", "--wrap", "--lock", "--expected-sha256", "--target"]),
        "writer-view": Rule(values: ["--zoom", "--rulers", "--target"], flags: ["--fit"]),
        "logs": Rule(values: ["--tail"]),
        "open": Rule(values: ["--id"], flags: ["--show"], paths: 0...1), "resolve": Rule(values: ["--id"]),
        "inspect": Rule(paths: 1...1),
        "build": Rule(values: ["--output", "--main"], flags: ["--scratch", "--submission-check"], paths: 1...1),
        "compile": Rule(flags: ["--scratch", "--submission-check", "--wait"]),
        "submission-compare": Rule(flags: ["--anonymous", "--status"]),
        "replace": Rule(values: ["--file", "--source-file", "--expected-sha256"]),
        "edit": Rule(values: ["--target", "--file", "--find", "--start", "--length", "--replace", "--source-file", "--expected-sha256"], flags: ["--dry-run"], paths: 0...1),
        "create-file": Rule(values: ["--target", "--project", "--file", "--text", "--source-file"], paths: 0...1),
        "new-project": Rule(paths: 1...1),
        "rename": Rule(values: ["--file", "--name", "--kind"]),
        "files": Rule(values: ["--target", "--project", "--folder", "--query", "--limit", "--offset"]),
        "move": Rule(values: ["--file", "--to", "--into", "--target", "--project"], flags: ["--dry-run"]),
        "trash": Rule(values: ["--file", "--target", "--project"], flags: ["--dry-run"]),
        "mkdir": Rule(values: ["--folder", "--target", "--project"]),
        "add-files": Rule(values: ["--into", "--target", "--project"], flags: ["--dry-run"], paths: 1...20),
        "export": Rule(values: ["--kind", "--output", "--pages", "--main", "--file"], paths: 0...1),
        "transform": Rule(values: ["--action", "--file", "--start", "--length", "--expected-sha256"], flags: ["--apply"]),
        "review": Rule(values: ["--file", "--format", "--output"], flags: ["--run", "--stop", "--clear", "--criteria"], paths: 0...1),
        "pdf-regions": Rule(values: ["--page", "--region", "--output", "--expected-sha256"], flags: ["--tables"], paths: 1...1),
        "pdf-read": Rule(values: ["--page", "--find", "--render"], paths: 0...1),
        "comments": Rule(values: ["--format", "--output"], paths: 0...1),
        "combine": Rule(values: ["--output"], paths: 2...Int.max),
        "compress": Rule(values: ["--output", "--quality"], flags: ["--grayscale"], paths: 1...1),
        "reference": Rule(values: ["--id", "--output", "--limit", "--offset", "--query", "--context", "--library", "--libraries", "--source-file", "--expected-revision", "--into", "--expected-base-revision", "--attachment", "--kind", "--page", "--start", "--length", "--expected-sha256", "--sort", "--order"], flags: ["--trash"], paths: 1...1),
        "surf": Rule(values: ["--query", "--folder"], paths: 1...1),
        "library-search": Rule(values: ["--offset", "--limit"], flags: ["--no-boost"], paths: 1...Int.max)
    ]

    private static let actionOptions: [String: [String: Set<String>]] = [
        "surf": ["search": ["--query"], "download": ["--query", "--folder"]],
        "shelter": [
            "list": ["--folder", "--query", "--limit", "--offset"],
            "read": excerptOptions.union(["--file"]),
            "edit": ["--file", "--find", "--start", "--length", "--replace", "--source-file", "--expected-sha256", "--dry-run"],
            "open": ["--file", "--show"],
            "create": ["--file", "--text", "--source-file"],
            "mkdir": ["--folder"],
            "move": ["--file", "--to", "--dry-run"],
            "rename": ["--file", "--name"],
            "trash": ["--file", "--dry-run"]
        ],
        "extensions": [
            "list": ["--format"], "show": ["--id", "--format"], "set": ["--id", "--state", "--acknowledge-live-sync"],
            "connect": ["--id", "--vault"], "disconnect": ["--id"], "open": ["--id", "--show"]
        ],
        "overleaf": [
            "list": ["--query"],
            "show": ["--id", "--connection", "--target"],
            "open": ["--id", "--connection", "--target", "--show"],
            "read": excerptOptions.union(["--id", "--connection", "--target", "--file"]),
            "review": ["--id", "--connection", "--target", "--format", "--output"],
            "file-conflicts": ["--id", "--connection", "--target", "--file"],
            "resolve-files": ["--id", "--connection", "--target", "--source-file"]
        ],
        "reference": [
            "libraries": [],
            "storage": [],
            "list": ["--limit", "--offset", "--query", "--trash", "--library", "--sort", "--order"],
            "evidence": ["--id", "--attachment", "--page"],
            "passages": ["--id"],
            "save-passage": ["--id", "--attachment", "--page", "--start", "--length", "--expected-sha256"],
            "suggest": ["--query", "--context", "--library", "--libraries", "--limit"],
            "citation": ["--id", "--kind"],
            "show": ["--id"],
            "export": ["--id", "--output", "--library"],
            "import": ["--library", "--source-file"],
            "collect": ["--library", "--source-file"],
            "import-review": ["--library", "--limit", "--offset"],
            "keep-import": ["--id", "--expected-revision"],
            "merge-import": ["--id", "--expected-revision", "--into", "--expected-base-revision"],
            "update": ["--id", "--expected-revision", "--source-file"],
            "attach": ["--id", "--expected-revision", "--source-file"],
            "recognise": ["--id", "--expected-revision"],
            "trash": ["--id", "--expected-revision"],
            "restore": ["--id", "--expected-revision"],
            "regenerate-key": ["--id", "--expected-revision"],
            "detach": ["--id", "--expected-revision", "--attachment"]
        ],
    ]

    static func actionNames(_ command: String) -> [String] {
        actionOptions[command]?.keys.sorted() ?? []
    }

    static func helpOptions(_ command: String, action: String?) -> [String] {
        if let action { return (actionOptions[command]?[action] ?? []).union(["--json"]).sorted() }
        guard let rule = rule(for: command) else { return [] }
        return rule.values.union(rule.flags).union(["--json"]).sorted()
    }

    private static func rule(for command: String) -> Rule? {
        guard var rule = rules[command] else { return nil }
        if ["status", "diagnostics", "read", "select", "replace", "save", "compile", "history", "transform", "rename", "export", "logs", "submission-compare", "review", "pdf-read", "comments"].contains(command) { rule.values.insert("--target") }
        return rule
    }

    @discardableResult static func validate(command: String, options: [String]) throws -> [String: String] {
        try parse(command: command, options: options).values
    }

    static var commands: Set<String> { Set(rules.keys.filter { !$0.hasPrefix("--") }) }

    static func parse(command: String, options: [String]) throws -> Parsed {
        guard let rule = rule(for: command) else { throw Failure("Unknown command. Use remile --help.") }
        var seen: Set<String> = [], positionals: [String] = [], files: [String] = [], values: [String: String] = [:], index = 0
        while index < options.count {
            let token = options[index]
            let pieces = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let inline = pieces.count == 2 && rule.values.contains(String(pieces[0]))
            let argument = inline ? String(pieces[0]) : token
            if rule.values.contains(argument) || rule.flags.contains(argument) {
                let acceptsBatch = ["move", "trash"].contains(command) ||
                    (command == "shelter" && ["move", "trash"].contains(positionals.first ?? ""))
                guard seen.insert(argument).inserted || (argument == "--file" && acceptsBatch) else {
                    throw Failure("Duplicate option: \(argument).")
                }
                if rule.values.contains(argument) {
                    let value: String
                    if inline {
                        value = String(pieces[1])
                    } else {
                        guard index + 1 < options.count, !options[index + 1].hasPrefix("--") else {
                            throw Failure("Provide a value for \(argument).")
                        }
                        index += 1
                        value = options[index]
                    }
                    guard !value.isEmpty || argument == "--replace" || argument == "--text" else {
                        throw Failure("Provide a value for \(argument).")
                    }
                    if argument == "--file" {
                        files.append(value)
                        if values[argument] == nil { values[argument] = value }
                    } else { values[argument] = value }
                }
            } else if argument == "--json" {
                guard seen.insert(argument).inserted else { throw Failure("Duplicate option: --json.") }
            } else if argument == "--", command == "library-search" {
                positionals.append(contentsOf: options.dropFirst(index + 1))
                break
            } else if argument.hasPrefix("--") {
                throw Failure("Unknown option: \(argument).")
            } else {
                positionals.append(argument)
                // Existing handlers use the first argument as their document path.
                if command != "library-search", positionals.count == 1,
                   options[..<index].contains(where: { $0 != "--json" }) {
                    throw Failure("Place the input path before options.")
                }
            }
            index += 1
        }
        let json = seen.remove("--json") != nil
        if command == "submission-compare", seen.contains("--status"), seen.contains("--anonymous") {
            throw Failure("Use --anonymous to start a check or --status to read its results.")
        }
        guard rule.paths.contains(positionals.count) else { throw Failure("Provide the expected input path or query. Use --cli help.") }
        guard files.count <= 200, Set(files).count == files.count else {
            throw Failure("Choose up to 200 distinct paths with --file.")
        }
        let renderedRead = command == "read" && values["--format"] == "text"
        let renderedExport = command == "export" && values["--kind"].flatMap(TeXRenderedExport.Format.init(rawValue:)) != nil
        if renderedRead || renderedExport {
            guard values["--id"] == nil, values["--connection"] == nil else {
                throw Failure("Use an input path or --target for rendered text.")
            }
            if values["--main"] != nil, positionals.isEmpty { throw Failure("Use --main with a local project path.") }
            if let file = values["--file"], !OverleafSourceFiles.validPath(file) {
                throw Failure("Use a project-relative source path with --file.")
            }
        } else if command == "read" || command == "export" {
            guard (command == "read" || positionals.isEmpty), values["--format"] == nil, values["--pages"] == nil, values["--main"] == nil,
                  command != "export" || values["--file"] == nil else {
                throw Failure("Use read --format text or export --kind docx|markdown|text for rendered output.")
            }
            if command == "read", !positionals.isEmpty, values["--id"] != nil {
                throw Failure("Choose an absolute source path or --id.")
            }
        }
        if command == "read" || (["shelter", "overleaf"].contains(command) && positionals.first == "read") {
            if renderedRead, !seen.isDisjoint(with: excerptOptions) {
                throw Failure("Use --pages for rendered text or omit --format text for a source excerpt.")
            }
            if values["--find"] != nil && values["--start-line"] != nil {
                throw Failure("Choose --find or --start-line.")
            }
            if let value = values["--start-line"], Int(value).map({ $0 > 0 }) != true {
                throw Failure("Use a positive --start-line.")
            }
            if let value = values["--lines"], Int(value).map({ (1...500).contains($0) }) != true {
                throw Failure("Use --lines between 1 and 500.")
            }
            if let value = values["--before"] {
                let lines = values["--lines"].flatMap(Int.init) ?? 80
                guard values["--find"]?.isEmpty == false, let before = Int(value), (0..<lines).contains(before) else {
                    throw Failure("Use --before with --find and choose a value smaller than --lines (default 80).")
                }
            }
        }
        if command == "edit" || (command == "shelter" && positionals.first == "edit") {
            guard (values["--find"]?.isEmpty == false || values["--start"] != nil),
                  values["--find"] == nil || values["--start"] == nil,
                  values["--find"] != "", values["--expected-sha256"] != nil else {
                throw Failure("Use --find TEXT or --start UTF16 and the --expected-sha256 from read.")
            }
            guard (values["--replace"] != nil) != (values["--source-file"] != nil) else {
                throw Failure("Provide the replacement with --replace or --source-file.")
            }
        }
        if command == "create-file" {
            if let path = positionals.first {
                let writer = (path as NSString).pathExtension.lowercased() == "docx"
                guard values["--file"] == nil, values["--target"] == nil, values["--project"] == nil,
                      writer || EditorSourceRead.isTextSource(path) else {
                    throw Failure("Choose a new absolute text source or DOCX path, or use --file in a project.")
                }
            } else {
                guard let file = values["--file"], OverleafSourceFiles.validPath(file), OverleafSourceFiles.source(file) else {
                    throw Failure("Use a new project-relative source with --file, or give an absolute file path.")
                }
            }
            guard values["--text"] == nil || values["--source-file"] == nil else {
                throw Failure("Choose --text or --source-file for the initial contents.")
            }
        }
        if let root = values["--project"] {
            guard root.hasPrefix("/") else { throw Failure("Provide an absolute directory with --project.") }
            guard values["--target"] == nil else { throw Failure("Choose either --project or --target.") }
        }
        if ["move", "trash"].contains(command) {
            guard !files.isEmpty, files.allSatisfy(OverleafSourceFiles.validPath) else {
                throw Failure("Choose project-relative paths with --file.")
            }
        }
        if command == "move" {
            let renamed = values["--to"], folder = values["--into"]
            guard (renamed == nil) != (folder == nil),
                  renamed.map({ files.count == 1 && OverleafSourceFiles.validPath($0) }) ?? true else {
                throw Failure("Use --to NEW_PATH for one item or --into FOLDER for one or more items.")
            }
        }
        if let folder = values["--into"], folder != ".", !OverleafSourceFiles.validPath(folder) {
            throw Failure("Choose a project folder with --into or use --into . for the project root.")
        }
        if command == "files" || command == "mkdir" {
            if let folder = values["--folder"], !(command == "files" && folder == "."), !OverleafSourceFiles.validPath(folder) {
                throw Failure("Choose a project-relative folder.")
            }
            if command == "mkdir", values["--folder"] == nil { throw Failure("Provide a new path with --folder.") }
            if let limit = values["--limit"], Int(limit).map({ (1...200).contains($0) }) != true { throw Failure("Use --limit between 1 and 200.") }
            if let offset = values["--offset"], Int(offset).map({ $0 >= 0 }) != true { throw Failure("Use a non-negative --offset.") }
        }
        if command == "read", let id = values["--id"] {
            let overleaf = OverleafProjectID.parse(id) != nil
            guard overleaf || LocalDocumentIDs.parse(id) != nil else {
                throw Failure("Use a local: or overleaf: ID copied from remile.")
            }
            if let connection = values["--connection"], !overleaf || UUID(uuidString: connection) == nil {
                throw Failure("Use a connection UUID with an Overleaf project ID.")
            }
            if let file = values["--file"], !OverleafSourceFiles.validPath(file) {
                throw Failure("Use a project-relative source path with --file.")
            }
        } else if command == "read", values["--connection"] != nil {
            throw Failure("Use --connection with an Overleaf project ID.")
        }
        if command == "resolve" || (command == "open" && values["--id"] != nil) {
            guard positionals.isEmpty, values["--id"].flatMap(LocalDocumentIDs.parse) != nil else {
                throw Failure("Use --id local:UUID from a remile copy action.")
            }
        } else if command == "open", positionals.isEmpty {
            throw Failure("Provide an absolute path or a local document ID.")
        }
        if command == "open", !seen.contains("--show") { throw Failure("Add --show to open a document in the app.") }
        if actionOptions[command] == nil, command != "library-search",
           positionals.contains(where: { !$0.hasPrefix("/") }) { throw Failure("Provide absolute input paths.") }
        if !["overleaf", "add-files"].contains(command), values["--target"] != nil, !positionals.isEmpty { throw Failure("Choose a document path or --target, not both.") }
        if command == "library-search" {
            let limit = try values["--limit"].map { value in
                guard let limit = Int(value), (1...200).contains(limit) else { throw Failure("Use a search limit between 1 and 200.") }
                return limit
            } ?? 200
            if let value = values["--offset"], Int(value).map({ $0 >= 0 && $0 <= Int.max - limit - 1 }) != true {
                throw Failure("Use a non-negative search offset.")
            }
        }
        if command == "writer-page" || command == "writer-object" {
            if let value = values["--columns"], !["1", "2"].contains(value) { throw Failure("Choose 1 or 2 columns.") }
            for key in ["--top-line", "--bottom-line", "--page-numbers", "--wrap", "--lock"] {
                if let value = values[key], !["on", "off"].contains(value) { throw Failure("Use on or off for \(key).") }
            }
            if command == "writer-object", values["--id"].flatMap(UUID.init(uuidString:)) == nil { throw Failure("Choose an object ID from read.") }
            if (values["--header"] != nil && seen.contains("--clear-header")) || (values["--footer"] != nil && seen.contains("--clear-footer")) { throw Failure("Choose text or clear for each field.") }
            let changes = seen.subtracting(["--id", "--target", "--expected-sha256"])
            if !changes.isEmpty, values["--expected-sha256"] == nil { throw Failure("Read the document and provide --expected-sha256 before editing.") }
        }
        if command == "writer-view" {
            if let value = values["--zoom"], Double(value).map({ $0.isFinite && (0.25...2).contains($0) }) != true { throw Failure("Use --zoom between 0.25 and 2.") }
            if let value = values["--rulers"], !["on", "off"].contains(value) { throw Failure("Use --rulers on or off.") }
            if values["--zoom"] != nil && seen.contains("--fit") { throw Failure("Choose --zoom or --fit.") }
        }
        if command == "surf" {
            guard let action = positionals.first, let allowed = actionOptions[command]?[action],
                  seen.isSubset(of: allowed), let query = values["--query"],
                  !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.count <= 500 else {
                throw Failure("Use remile surf --help to choose an action and provide a query of up to 500 characters.")
            }
            if action == "download", values["--folder"]?.hasPrefix("/") != true {
                throw Failure("Provide an absolute destination folder with --folder.")
            }
        }
        if command == "shelter" || command == "extensions" {
            guard let action = positionals.first, let allowed = actionOptions[command]?[action], seen.isSubset(of: allowed) else {
                throw Failure("Use remile \(command) --help to choose an action and its options.")
            }
            if command == "shelter" {
                guard files.allSatisfy(ShelterCommands.validPath) else {
                    throw Failure("Use Shelter-relative paths from shelter list.")
                }
                for key in ["--file", "--folder", "--to"] {
                    if let path = values[key], !ShelterCommands.validPath(path),
                       !(path == "." && ["--folder", "--to"].contains(key) && action != "mkdir") {
                        throw Failure("Use a Shelter-relative path from shelter list.")
                    }
                }
                if action != "list", values[action == "mkdir" ? "--folder" : "--file"] == nil {
                    throw Failure("Provide the Shelter-relative path. See remile shelter \(action) --help.")
                }
                if action == "create", values["--text"] != nil, values["--source-file"] != nil {
                    throw Failure("Choose --text or --source-file for the initial contents.")
                }
                if action == "move", values["--to"] == nil { throw Failure("Provide --to FOLDER or --to . for the Shelter root.") }
                if action == "rename", values["--name"] == nil { throw Failure("Provide --name without the filename extension.") }
                for (key, minimum, maximum) in [("--limit", 1, 200), ("--offset", 0, Int.max)] {
                    if let value = values[key], Int(value).map({ (minimum...maximum).contains($0) }) != true {
                        throw Failure("Use a valid integer for \(key).")
                    }
                }
            } else {
                if action != "list", action != "open", values["--id"] == nil { throw Failure("Choose --id from extensions list.") }
                if action == "set", !["on", "off"].contains(values["--state"] ?? "") { throw Failure("Use --state on or off.") }
                if action == "connect", values["--vault"]?.hasPrefix("/") != true { throw Failure("Provide an absolute --vault path.") }
                if let format = values["--format"], !["json", "text"].contains(format) { throw Failure("Use --format json or text.") }
                if seen.contains("--acknowledge-live-sync"), values["--id"] != "overleaf-live-sync" || values["--state"] != "on" {
                    throw Failure("Use --acknowledge-live-sync with --id overleaf-live-sync --state on.")
                }
            }
            if action == "open", !seen.contains("--show") { throw Failure("Add --show to open the workspace.") }
        }
        if command == "overleaf" {
            guard let action = positionals.first, let allowed = actionOptions[command]?[action] else {
                throw Failure("Use remile overleaf --help to choose an action.")
            }
            guard seen.isSubset(of: allowed) else { throw Failure("This option is not supported by the Overleaf action.") }
            if positionals.first != "list", values["--id"].flatMap(OverleafProjectID.parse) == nil { throw Failure("Provide --id overleaf:PROJECT_ID from Copy project ID.") }
            if action == "read", values["--file"] == nil { throw Failure("Provide a project-relative --file.") }
            if action == "file-conflicts", let file = values["--file"], !OverleafSourceFiles.validPath(file) {
                throw Failure("Provide a project-relative --file.")
            }
            if action == "resolve-files", values["--source-file"]?.hasPrefix("/") != true {
                throw Failure("Provide an absolute --source-file for the reviewed choices.")
            }
            if positionals.first == "review" {
                if let format = values["--format"], !["json", "markdown", "bundle"].contains(format) { throw Failure("Use json, markdown or bundle for review export.") }
                if let output = values["--output"], !output.hasPrefix("/") { throw Failure("Use an absolute output path.") }
                if values["--format"] == "bundle", values["--output"] == nil { throw Failure("Provide --output /absolute/new-review.zip.") }
            }
            if let connection = values["--connection"], UUID(uuidString: connection) == nil { throw Failure("Use a connection UUID from overleaf list.") }
        }
        if command == "reference" {
            guard let action = positionals.first, let allowed = actionOptions[command]?[action] else {
                throw Failure("Use remile reference --help to choose an action.")
            }
            switch action {
            case "list":
                if let sort = values["--sort"], !["title", "author", "publication", "year", "publisher", "key", "type", "added"].contains(sort) { throw Failure("Choose a supported reference column.") }
                if let order = values["--order"], !["asc", "desc"].contains(order) { throw Failure("Use --order asc or desc.") }
            case "evidence": guard values["--id"] != nil, values["--attachment"] != nil else { throw Failure("Provide --id and --attachment.") }
            case "passages": guard values["--id"] != nil else { throw Failure("Provide --id for saved passages.") }
            case "save-passage":
                guard allowed.allSatisfy({ values[$0] != nil }) else { throw Failure("Provide reference, attachment, PDF hash, page and UTF-16 range.") }
            case "suggest":
                guard (values["--library"] != nil) != (values["--libraries"] != nil) else { throw Failure("Choose --library or --libraries for citation suggestions.") }
                if let raw = values["--libraries"] {
                    let ids = raw.split(separator: ",", omittingEmptySubsequences: false)
                    guard !ids.isEmpty, ids.count <= 64, ids.allSatisfy({ UUID(uuidString: String($0)) != nil }) else { throw Failure("Use up to 64 library IDs separated by commas.") }
                }
            case "citation": guard values["--id"] != nil, ["latex", "markdown"].contains(values["--kind"] ?? "latex") else { throw Failure("Provide --id and --kind latex or markdown.") }
            case "show": guard values["--id"] != nil else { throw Failure("Provide --id for reference show.") }
            case "import", "collect": guard values["--library"] != nil && values["--source-file"] != nil else { throw Failure("Import requires --library and --source-file.") }
            case "update", "attach": guard values["--id"] != nil && values["--expected-revision"] != nil && values["--source-file"] != nil else { throw Failure("Provide --id, --expected-revision and --source-file.") }
            case "merge-import":
                guard allowed.allSatisfy({ values[$0].flatMap(UUID.init(uuidString:)) != nil }) else {
                    throw Failure("Provide both reference IDs and their revisions.")
                }
            case "keep-import", "recognise", "trash", "restore", "regenerate-key": guard values["--id"] != nil && values["--expected-revision"] != nil else { throw Failure("Provide --id and --expected-revision.") }
            case "detach": guard values["--id"] != nil && values["--expected-revision"] != nil && values["--attachment"] != nil else { throw Failure("Provide --id, --expected-revision and --attachment.") }
            default: break
            }
            guard seen.isSubset(of: allowed) else { throw Failure("This option is not supported by the reference action.") }
            if let context = values["--context"], context.utf16.count > 1200 { throw Failure("Use a citation context of up to 1200 characters.") }
            if let id = values["--id"], UUID(uuidString: id) == nil { throw Failure("Use a valid reference ID.") }
            if let id = values["--library"], UUID(uuidString: id) == nil { throw Failure("Use a valid library ID.") }
            let maximumLimit = action == "suggest" ? 50 : 200
            if let limit = values["--limit"], Int(limit).map({ (1...maximumLimit).contains($0) }) != true {
                throw Failure("Use --limit between 1 and \(maximumLimit).")
            }
            if let offset = values["--offset"], Int(offset).map({ $0 >= 0 }) != true { throw Failure("Use a non-negative --offset.") }
        }
        for key in ["--target", "--expected-revision", "--attachment"] {
            if let value = values[key], UUID(uuidString: value) == nil { throw Failure("Use a valid UUID for \(key).") }
        }
        if let source = values["--source-file"], !source.hasPrefix("/") { throw Failure("Use an absolute --source-file path.") }
        for key in ["--start", "--length", "--page", "--tail"] {
            if let value = values[key] {
                guard let number = Int(value), number >= (key == "--page" || key == "--tail" ? 1 : 0) else { throw Failure("Provide a valid \(key == "--page" || key == "--tail" ? "positive" : "non-negative") integer for \(key).") }
            }
        }
        if values["--length"] != nil, values["--start"] == nil { throw Failure("Use --start with --length.") }
        if let start = values["--start"].flatMap(Int.init), let length = values["--length"].flatMap(Int.init), start.addingReportingOverflow(length).overflow { throw Failure("The source range is too large.") }
        if let hash = values["--expected-sha256"], hash.count != 64 || !hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) { throw Failure("Use the lowercase SHA-256 returned by read.") }
        return Parsed(values: values, flags: rule.flags.intersection(seen).union(json ? ["--json"] : []), positionals: positionals, files: files)
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}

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
    }

    private static let rules: [String: Rule] = [
        "overleaf": Rule(values: ["--id", "--connection", "--file", "--query", "--target", "--format", "--output"], flags: ["--show"], paths: 1...1),
        "help": Rule(), "--help": Rule(), "version": Rule(), "--version": Rule(),
        "documents": Rule(), "doctor": Rule(), "status": Rule(), "diagnostics": Rule(), "save": Rule(values: ["--output"]), "history": Rule(),
        "read": Rule(values: ["--id", "--connection", "--file", "--format", "--pages", "--main"], paths: 0...1), "select": Rule(values: ["--file"]),
        "writer-page": Rule(values: ["--header", "--footer", "--top-line", "--bottom-line", "--page-numbers", "--columns", "--expected-sha256", "--target"], flags: ["--clear-header", "--clear-footer"]),
        "writer-object": Rule(values: ["--id", "--wrap", "--lock", "--expected-sha256", "--target"]),
        "writer-view": Rule(values: ["--zoom", "--rulers", "--target"], flags: ["--fit"]),
        "logs": Rule(values: ["--tail"]),
        "open": Rule(values: ["--id"], flags: ["--show"], paths: 0...1), "resolve": Rule(values: ["--id"]),
        "inspect": Rule(paths: 1...1),
        "build": Rule(values: ["--output", "--main"], flags: ["--scratch", "--submission-check"], paths: 1...1),
        "compile": Rule(flags: ["--scratch", "--submission-check", "--wait"]),
        "submission-compare": Rule(flags: ["--status"]),
        "replace": Rule(values: ["--file", "--source-file", "--expected-sha256"]),
        "edit": Rule(values: ["--target", "--file", "--find", "--start", "--length", "--replace", "--expected-sha256"], flags: ["--dry-run"]),
        "create-file": Rule(values: ["--target", "--file", "--text", "--source-file"]),
        "rename": Rule(values: ["--file", "--name", "--kind"]),
        "files": Rule(values: ["--target"]),
        "move": Rule(values: ["--file", "--to", "--target"]),
        "export": Rule(values: ["--kind", "--output", "--pages", "--main", "--file"], paths: 0...1),
        "transform": Rule(values: ["--action", "--file", "--start", "--length", "--expected-sha256"], flags: ["--apply"]),
        "review": Rule(values: ["--file", "--format", "--output"], flags: ["--run", "--stop", "--clear", "--criteria"], paths: 0...1),
        "pdf-regions": Rule(values: ["--page", "--region", "--output", "--expected-sha256"], flags: ["--tables"], paths: 1...1),
        "pdf-read": Rule(values: ["--page", "--find", "--render"], paths: 0...1),
        "comments": Rule(values: ["--format", "--output"], paths: 0...1),
        "combine": Rule(values: ["--output"], paths: 2...Int.max),
        "compress": Rule(values: ["--output", "--quality"], flags: ["--grayscale"], paths: 1...1),
        "reference": Rule(values: ["--id", "--output", "--limit", "--offset", "--query", "--context", "--library", "--libraries", "--source-file", "--expected-revision", "--attachment", "--kind", "--page", "--start", "--length", "--expected-sha256", "--sort", "--order"], flags: ["--trash"], paths: 1...1),
        "library-search": Rule(values: ["--offset"], flags: ["--no-boost"], paths: 1...Int.max)
    ]

    private static let actionOptions: [String: [String: Set<String>]] = [
        "overleaf": [
            "list": ["--query"],
            "show": ["--id", "--connection", "--target"],
            "open": ["--id", "--connection", "--target", "--show"],
            "read": ["--id", "--connection", "--target", "--file"],
            "review": ["--id", "--connection", "--target", "--format", "--output"]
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
        var seen: Set<String> = [], positionals: [String] = [], values: [String: String] = [:], index = 0
        while index < options.count {
            let token = options[index]
            let pieces = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let inline = pieces.count == 2 && rule.values.contains(String(pieces[0]))
            let argument = inline ? String(pieces[0]) : token
            if rule.values.contains(argument) || rule.flags.contains(argument) {
                guard seen.insert(argument).inserted else { throw Failure("Duplicate option: \(argument).") }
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
                    values[argument] = value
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
                if command != "library-search", positionals.count == 1, index != 0 { throw Failure("Place the input path before options.") }
            }
            index += 1
        }
        let json = seen.remove("--json") != nil
        guard rule.paths.contains(positionals.count) else { throw Failure("Provide the expected input path or query. Use --cli help.") }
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
            guard positionals.isEmpty, values["--format"] == nil, values["--pages"] == nil, values["--main"] == nil,
                  command != "export" || values["--file"] == nil else {
                throw Failure("Use read --format text or export --kind docx|markdown|text for rendered output.")
            }
        }
        if command == "edit" {
            guard (values["--find"]?.isEmpty == false || values["--start"] != nil),
                  values["--find"] == nil || values["--start"] == nil,
                  values["--find"] != "", values["--replace"] != nil, values["--expected-sha256"] != nil else {
                throw Failure("Use --find TEXT or --start UTF16 with --replace and --expected-sha256 from read.")
            }
        }
        if command == "create-file" {
            guard let file = values["--file"], OverleafSourceFiles.validPath(file), OverleafSourceFiles.source(file) else {
                throw Failure("Use a new project-relative .tex, .bib, .sty or .cls path with --file.")
            }
            guard values["--text"] == nil || values["--source-file"] == nil else {
                throw Failure("Choose --text or --source-file for the initial contents.")
            }
        }
        if command == "move" {
            guard let source = values["--file"], let destination = values["--to"],
                  OverleafSourceFiles.validPath(source), OverleafSourceFiles.validPath(destination) else {
                throw Failure("Provide project-relative paths with --file and --to.")
            }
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
        if command != "library-search", command != "reference", command != "overleaf", positionals.contains(where: { !$0.hasPrefix("/") }) { throw Failure("Provide absolute input paths.") }
        if command != "overleaf", values["--target"] != nil, !positionals.isEmpty { throw Failure("Choose a document path or --target, not both.") }
        if command == "library-search", let value = values["--offset"], Int(value).map({ $0 >= 0 && $0 <= Int.max - 201 }) != true { throw Failure("Use a non-negative search offset.") }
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
        if command == "overleaf" {
            guard let action = positionals.first, let allowed = actionOptions[command]?[action] else {
                throw Failure("Use remile overleaf --help to choose an action.")
            }
            guard seen.isSubset(of: allowed) else { throw Failure("This option is not supported by the Overleaf action.") }
            if positionals.first != "list", values["--id"].flatMap(OverleafProjectID.parse) == nil { throw Failure("Provide --id overleaf:PROJECT_ID from Copy project ID.") }
            if positionals.first == "read", values["--file"] == nil { throw Failure("Provide a project-relative --file.") }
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
            case "recognise", "trash", "restore", "regenerate-key": guard values["--id"] != nil && values["--expected-revision"] != nil else { throw Failure("Provide --id and --expected-revision.") }
            case "detach": guard values["--id"] != nil && values["--expected-revision"] != nil && values["--attachment"] != nil else { throw Failure("Provide --id, --expected-revision and --attachment.") }
            default: break
            }
            guard seen.isSubset(of: allowed) else { throw Failure("This option is not supported by the reference action.") }
            if let context = values["--context"], context.utf16.count > 1200 { throw Failure("Use a citation context of up to 1200 characters.") }
            if let id = values["--id"], UUID(uuidString: id) == nil { throw Failure("Use a valid reference ID.") }
            if let id = values["--library"], UUID(uuidString: id) == nil { throw Failure("Use a valid library ID.") }
            if let limit = values["--limit"], Int(limit).map({ (1...200).contains($0) }) != true { throw Failure("Use --limit between 1 and 200.") }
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
        return Parsed(values: values, flags: rule.flags.intersection(seen).union(json ? ["--json"] : []), positionals: positionals)
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}

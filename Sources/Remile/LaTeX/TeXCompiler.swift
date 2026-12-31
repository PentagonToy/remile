import Foundation
import PDFKit

struct TeXConfiguration: Sendable {
    enum Engine: String, CaseIterable { case automatic = "Automatic", pdf = "pdfLaTeX", xe = "XeLaTeX", lua = "LuaLaTeX" }
    var directory: String
    var engine: Engine
    var bibliography = true
    var timeLimit = 180
    static let timeLimitOptions = [90, 180, 300, 600]
    static func validatedTimeLimit(_ value: Int?) -> Int { value.flatMap { (1...1800).contains($0) ? $0 : nil } ?? 180 }
    var timeLimitSeconds: TimeInterval { TimeInterval(Self.validatedTimeLimit(timeLimit)) }
    static var current: Self { Self(directory: UserDefaults.standard.string(forKey: "latex.binDirectory") ?? "/Library/TeX/texbin", engine: Engine(rawValue: UserDefaults.standard.string(forKey: "latex.engine") ?? "") ?? .automatic, bibliography: UserDefaults.standard.object(forKey: "latex.bibliography") as? Bool ?? true, timeLimit: validatedTimeLimit(UserDefaults.standard.object(forKey: "latex.compileTimeLimit") as? Int)) }
    private static let fontMarkers = ["fontspec", "\\setmainfont"].map { ($0, Data($0.utf8)) }
    func resolvedEngine(buffers: [String: String], submissionCheck: Bool) -> Engine {
        if submissionCheck { return .pdf }
        if engine != .automatic { return engine }
        for source in buffers.values {
            // Skip Unicode matching unless the source contains an ASCII marker.
            let bytes = Data(source.utf8)
            for (marker, pattern) in Self.fontMarkers where bytes.range(of: pattern) != nil {
                if source.contains(marker) { return .xe }
            }
        }
        return .pdf
    }
    func missingTools(buffers: [String: String], submissionCheck: Bool = false) -> [String] {
        if !submissionCheck, engine == .automatic, installed("pdflatex"), installed("xelatex") {
            return installed("latexmk") ? [] : ["latexmk"]
        }
        return missingTools(for: resolvedEngine(buffers: buffers, submissionCheck: submissionCheck), submissionCheck: submissionCheck)
    }
    fileprivate func missingTools(for resolved: Engine, submissionCheck: Bool) -> [String] {
        let names = (submissionCheck ? [] : ["latexmk"]) + [Self.program(for: resolved)]
        return names.filter { !installed($0) }
    }
    private func installed(_ name: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: URL(fileURLWithPath: directory).appendingPathComponent(name).path)
    }
    static func program(for engine: Engine) -> String {
        engine == .xe ? "xelatex" : engine == .lua ? "lualatex" : "pdflatex"
    }
    // MacTeX installs Ghostscript in /usr/local/bin, including on Apple Silicon.
    var executablePath: String { directory + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" }
    var available: Bool { installed("latexmk") }
}

struct TeXInstallation: Sendable {
    let directory: URL
    let name: String

    static func alternatives(excluding active: String, under root: URL = URL(fileURLWithPath: "/usr/local/texlive")) -> [Self] {
        let manager = FileManager.default
        let releases = (try? manager.contentsOfDirectory(atPath: root.path)) ?? []
        var seen = Set([URL(fileURLWithPath: active).resolvingSymlinksInPath().path])
        var alternatives: [Self] = []
        for release in releases.sorted(by: >) where release.range(of: #"^[0-9]{4}(basic)?$"#, options: .regularExpression) != nil {
            let bin = root.appendingPathComponent(release).appendingPathComponent("bin")
            let architectures = (try? manager.contentsOfDirectory(atPath: bin.path)) ?? []
            for architecture in architectures.sorted() where architecture.hasSuffix("-darwin") {
                let directory = bin.appendingPathComponent(architecture).resolvingSymlinksInPath()
                guard seen.insert(directory.path).inserted,
                      manager.isExecutableFile(atPath: directory.appendingPathComponent("kpsewhich").path) else { continue }
                let name = release.hasSuffix("basic") ? "BasicTeX " + release.prefix(4) : "TeX Live " + release
                alternatives.append(Self(directory: directory, name: name))
            }
        }
        return alternatives
    }
}

/// Explicit compile jobs never run project rc files or save editor buffers to the original tree.
final class TeXCompileJob: @unchecked Sendable {
    enum Failure: LocalizedError {
        case timeLimit
        var errorDescription: String? { "Compilation time limit reached. Increase it in Settings → LaTeX → Compilation, then try again." }
    }
    enum SubmissionIssue: String, Codable, Sendable {
        case compiler, bibliography, unresolved, duplicateLabels, incomplete, externalSource
    }
    struct Result {
        let pdf: Data?; let log: String; let output: URL; let success: Bool
        var preview: Preview? = nil
        var submissionIssue: SubmissionIssue? = nil
        var usedSuppliedBibliography = false
        var labelFindings: [TeXDiagnostic] = []
        var compiledSources: Set<String> = []
        var firstPassLog: String? = nil
        var firstPassPDFText: String? = nil
    }
    struct Preview: Sendable {
        let root: URL
        let main: String
        let engine: TeXConfiguration.Engine
        let directory: String
        let bibliography: Bool
        let assets: [String: TeXSourceSnapshot.Asset]
        let buffers: [String: String]
        let output: URL

        func changes(since old: Preview) -> [String]? {
            guard root == old.root, main == old.main, engine == old.engine, directory == old.directory,
                  bibliography == old.bibliography, assets == old.assets, buffers.keys == old.buffers.keys else { return nil }
            let changes = buffers.keys.filter { !SourceDigest.same(buffers[$0], old.buffers[$0]) }
            guard changes.allSatisfy({ $0.lowercased().hasSuffix(".tex") && (buffers[$0]?.utf8.count ?? 0) <= 4_000_000 }) else { return nil }
            return changes
        }

        // Keep the last successful PDF and SyncTeX pair immutable until the new
        // build succeeds. APFS clones share unchanged graphics and converted EPS.
        func seed(from old: Preview, changes: [String]) throws {
            let manager = FileManager.default
            let source = output.appendingPathComponent("Source")
            let build = output.appendingPathComponent("Build")
            let previous = old.output.appendingPathComponent("Build")
            let name = (main as NSString).lastPathComponent as NSString
            let database = name.deletingPathExtension + ".fdb_latexmk"
            let rules = try String(contentsOf: previous.appendingPathComponent(database), encoding: .utf8)
            guard clonefile(old.output.appendingPathComponent("Source").path, source.path, 0) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
            for path in changes {
                try buffers[path]?.write(to: TeXFileSystem.url(path, root: source), atomically: true, encoding: .utf8)
            }
            try manager.createDirectory(at: build, withIntermediateDirectories: true)
            for file in try manager.contentsOfDirectory(at: previous, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
                guard ["aux", "bbl", "blg", "bcf", "toc", "lof", "lot", "out", "nav", "snm"].contains(file.pathExtension) else { continue }
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                try manager.copyItem(at: file, to: build.appendingPathComponent(file.lastPathComponent))
            }
            // latexmk records absolute output paths. Never let a new run target the old preview.
            try rules.replacingOccurrences(of: old.output.path + "/", with: output.path + "/")
                .write(to: build.appendingPathComponent(database), atomically: true, encoding: .utf8)
        }
    }
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private let publish: @Sendable (String) -> Void
    init(publish: @escaping @Sendable (String) -> Void = { _ in }) { self.publish = publish }
    func stop() { lock.lock(); cancelled = true; let active = process; lock.unlock(); if active?.isRunning == true { active?.interrupt() } }
    func checkCancellation() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }
    func run(root: URL, main: String, buffers: [String: String], configuration: TeXConfiguration, output: URL, scratch: Bool = false, submissionCheck: Bool = false, checkProject: Bool = false, usageReview: Bool = false, collectCompiledSources: Bool = false, captureFirstPassText: Bool = false, incremental: Bool = false, previous: Preview? = nil, prepared: () -> Void = {}) throws -> Result {
        let engine = configuration.resolvedEngine(buffers: buffers, submissionCheck: submissionCheck)
        if !checkProject, !configuration.missingTools(for: engine, submissionCheck: submissionCheck).isEmpty {
            throw CocoaError(.executableNotLoadable)
        }
        let manager = FileManager.default
        var temporaryTools: URL?
        defer { if let temporaryTools { try? manager.removeItem(at: temporaryTools) } }
        try manager.createDirectory(at: output, withIntermediateDirectories: true)
        let source = output.appendingPathComponent("Source"), build = output.appendingPathComponent("Build")
        let snapshotMode: TeXSourceSnapshot.Mode
        if submissionCheck { snapshotMode = .embeddedCheck }
        else if checkProject { snapshotMode = .projectCheck }
        else { snapshotMode = usageReview ? .usageReview : .regular }
        var preview: Preview?
        var seeded = false
        if incremental, snapshotMode == .regular {
            guard !manager.fileExists(atPath: source.path), !manager.fileExists(atPath: build.path),
                  !output.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else {
                throw CocoaError(.fileWriteFileExists)
            }
            let current = Preview(root: root, main: main, engine: engine, directory: configuration.directory,
                                  bibliography: configuration.bibliography, assets: try TeXSourceSnapshot.assets(root: root, buffers: buffers),
                                  buffers: buffers, output: output)
            preview = current
            if !scratch, let previous, let changes = current.changes(since: previous) {
                try checkCancellation()
                let stem = ((main as NSString).lastPathComponent as NSString).deletingPathExtension
                let prior = previous.output.appendingPathComponent("Build").appendingPathComponent(stem + ".pdf")
                if changes.isEmpty, manager.fileExists(atPath: previous.output.appendingPathComponent("Source").path),
                   manager.fileExists(atPath: prior.deletingPathExtension().appendingPathExtension("synctex.gz").path),
                   let data = try? Data(contentsOf: prior),
                   let log = try? String(contentsOf: previous.output.appendingPathComponent("compiler.log"), encoding: .utf8) {
                    return Result(pdf: data, log: "Reused the last preview.\n" + log.suffix(150000), output: prior, success: true, preview: previous)
                }
                do {
                    try current.seed(from: previous, changes: changes)
                    seeded = true
                } catch {
                    for folder in [source, build] where manager.fileExists(atPath: folder.path) {
                        try manager.removeItem(at: folder)
                    }
                }
            }
        }
        if !seeded { try TeXSourceSnapshot.write(root: root, buffers: buffers, to: source, mode: snapshotMode) }
        try manager.createDirectory(at: build, withIntermediateDirectories: true)
        prepared()
        let executable = URL(fileURLWithPath: configuration.directory).appendingPathComponent("latexmk")
        let flag = engine == .xe ? "-xelatex" : engine == .lua ? "-lualatex" : "-pdf"
        let name = ((main as NSString).lastPathComponent as NSString).deletingPathExtension
        let pdfURL = build.appendingPathComponent(name + ".pdf")
        let engineName = TeXConfiguration.program(for: engine)
        if checkProject, !manager.isExecutableFile(atPath: URL(fileURLWithPath: configuration.directory).appendingPathComponent(engineName).path) {
            throw TeXFileSystem.Failure(errorDescription: "\(engine.rawValue) is unavailable. Check the TeX folder in Settings.")
        }
        let logURL = output.appendingPathComponent("compiler.log"); manager.createFile(atPath: logURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: logURL); defer { try? handle.close() }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = configuration.executablePath
        if checkProject {
            for key in ["TEXINPUTS", "BIBINPUTS", "BSTINPUTS", "TEXMFOUTPUT"] { environment.removeValue(forKey: key) }
        } else if !submissionCheck, environment["TEXINPUTS"] == nil {
            // Keep project files first and prefer the packages shipped with the selected compiler.
            environment["TEXINPUTS"] = ".:!!$TEXMFDIST/tex/{latex,generic,}//:"
        }
        let deadline = Date().addingTimeInterval(configuration.timeLimitSeconds)
        try handle.write(contentsOf: Data("TeX binaries: \(configuration.directory)\nCompilation time limit: \(Int(configuration.timeLimitSeconds)) seconds.\n".utf8))
        var hasSuppliedBibliography = false
        if engine == .pdf || checkProject,
           let items = manager.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            let converter = URL(fileURLWithPath: configuration.directory).appendingPathComponent("epstopdf")
            for case let image as URL in items {
                let ext = image.pathExtension.lowercased()
                if checkProject, ext == "bbl" { hasSuppliedBibliography = true }
                guard engine == .pdf, ext == "eps" else { continue }
                let target = image.deletingPathExtension().path + "-eps-converted-to.pdf"
                guard !manager.fileExists(atPath: target) else { continue }
                guard manager.isExecutableFile(atPath: converter.path) else { throw TeXFileSystem.Failure(errorDescription: "EPS graphics need epstopdf from your TeX installation.") }
                let status = try execute(converter, arguments: ["--restricted", "--outfile=" + URL(fileURLWithPath: target).lastPathComponent, "./" + image.lastPathComponent], directory: image.deletingLastPathComponent(), environment: environment, log: handle, logURL: logURL, deadline: deadline)
                guard status == 0, manager.fileExists(atPath: target) else { throw TeXFileSystem.Failure(errorDescription: "Could not prepare the EPS graphic “\(image.lastPathComponent)”. See the build log.") }
            }
        }
        var firstPassLog: String?
        var firstPassPDFText: String?
        func latexOnly() throws -> Int32 {
            let tool = URL(fileURLWithPath: configuration.directory).appendingPathComponent(engineName)
            var status: Int32 = 0
            for pass in 1...3 {
                try handle.write(contentsOf: Data("Submission check: LaTeX pass \(pass)/3\n".utf8))
                status = try execute(tool, arguments: ["-interaction=nonstopmode", "-halt-on-error", "-file-line-error", "-no-shell-escape", "-recorder", "-synctex=1", "-output-directory=\(build.path)", "./" + main], directory: source, environment: environment, log: handle, logURL: logURL, deadline: deadline)
                if pass == 1, status == 0 {
                    firstPassLog = try? String(contentsOf: build.appendingPathComponent(name + ".log"), encoding: .utf8)
                    if captureFirstPassText, let data = try? Data(contentsOf: pdfURL) {
                        firstPassPDFText = PDFDocument(data: data)?.string
                    }
                }
                if status != 0 { break }
            }
            return status
        }
        func assess(_ status: Int32) throws -> Result {
            let finalLog = (try? Data(contentsOf: build.appendingPathComponent(name + ".log"))).map { String(decoding: $0, as: UTF8.self) } ?? ""
            let duplicateKeys = Self.duplicateLabelKeys(in: finalLog)
            let duplicateLabels = !duplicateKeys.isEmpty || finalLog.contains("LaTeX Warning: There were multiply-defined labels.")
            let recorder = (try? String(contentsOf: build.appendingPathComponent(name + ".fls"), encoding: .utf8)) ?? ""
            let rootPaths = [root.standardizedFileURL.path, root.resolvingSymlinksInPath().path]
            let sourcePrefix = source.resolvingSymlinksInPath().path + "/"
            let buildPrefix = build.resolvingSymlinksInPath().path + "/"
            var bibliographyDependency = false, suppliedBibliography = false, externalSource = false
            var compiledSources = Set<String>()
            for line in recorder.split(whereSeparator: \.isNewline) where line.hasPrefix("INPUT ") {
                let input = String(line.dropFirst(6))
                let ext = (input as NSString).pathExtension.lowercased()
                if ["bib", "bbl", "bst"].contains(ext) { bibliographyDependency = true }
                guard checkProject || !duplicateKeys.isEmpty || collectCompiledSources else { continue }
                let url = input.hasPrefix("/") ? URL(fileURLWithPath: input) : source.appendingPathComponent(input)
                let path = url.resolvingSymlinksInPath().path
                if path.hasPrefix(sourcePrefix) {
                    if checkProject && ext == "bbl" { suppliedBibliography = true }
                    if (!duplicateKeys.isEmpty || collectCompiledSources), ["tex", "ltx", "sty", "cls"].contains(ext) {
                        compiledSources.insert(String(path.dropFirst(sourcePrefix.count)))
                    }
                } else if checkProject, !path.hasPrefix(buildPrefix), ext == "bbl" || rootPaths.contains(where: { path.hasPrefix($0 + "/") }) {
                    externalSource = true
                }
            }
            let needsBibliography = finalLog.range(of: #"No file [^\n]*\.bbl"#, options: .regularExpression) != nil || finalLog.contains("Please (re)run Biber") || finalLog.contains("Please (re)run BibTeX")
            let unresolved = needsBibliography || finalLog.contains("undefined citations") || finalLog.contains("undefined references") || finalLog.range(of: #"Citation[^\n]*undefined"#, options: .regularExpression) != nil || finalLog.contains("Rerun to get cross-references right")
            let issue: SubmissionIssue?
            if externalSource { issue = .externalSource }
            else if status != 0 { issue = .compiler }
            else if (submissionCheck && bibliographyDependency) || needsBibliography { issue = .bibliography }
            else if unresolved { issue = .unresolved }
            else if duplicateLabels { issue = .duplicateLabels }
            else if recorder.isEmpty || finalLog.isEmpty { issue = .incomplete }
            else { issue = nil }
            let pdf = issue == nil ? try? Data(contentsOf: pdfURL) : nil
            let text = String(decoding: try Data(contentsOf: logURL), as: UTF8.self)
            let summary: String
            if pdf != nil {
                summary = submissionCheck ? "Submission check passed: references resolved without bibliography files or bibliography processors." : "Submission check passed with the current project files."
            } else {
                let reason: String
                switch issue {
                case .externalSource: reason = "A source file was read outside the snapshot."
                case .compiler: reason = "LaTeX compilation failed."
                case .bibliography where submissionCheck && bibliographyDependency: reason = "A bibliography file was read, including an external path."
                case .bibliography, .unresolved: reason = "Unresolved citations or references remain after compilation."
                case .duplicateLabels: reason = "Cross-reference labels are defined more than once."
                case .incomplete, nil: reason = "No complete build was produced."
                }
                summary = "Submission check failed: " + reason
            }
            try handle.write(contentsOf: Data((summary + "\n").utf8))
            return Result(pdf: pdf, log: String((text + summary + "\n").suffix(150000)), output: pdfURL, success: pdf != nil,
                          submissionIssue: pdf != nil ? nil : issue ?? .incomplete, usedSuppliedBibliography: suppliedBibliography,
                          labelFindings: Self.labelFindings(duplicateKeys, files: compiledSources, snapshot: source),
                          compiledSources: collectCompiledSources ? compiledSources : [], firstPassLog: firstPassLog,
                          firstPassPDFText: firstPassPDFText)
        }
        if submissionCheck {
            environment["TEXINPUTS"] = source.path + "//:"
            environment.removeValue(forKey: "TEXMFOUTPUT")
            try handle.write(contentsOf: Data("Submission check: fresh snapshot, no .bib/.bbl/.bst or cached auxiliary files. Three pdfLaTeX passes. BibTeX/Biber/latexmk not invoked. This uses the local TeX installation.\n".utf8))
            return try assess(latexOnly())
        }
        if checkProject, hasSuppliedBibliography {
            try handle.write(contentsOf: Data("Checking the supplied .bbl without a bibliography processor.\n".utf8))
            let result = try assess(latexOnly())
            if result.success || result.usedSuppliedBibliography || result.submissionIssue != .bibliography || !configuration.bibliography {
                return result
            }
            try manager.removeItem(at: build)
            try manager.createDirectory(at: build, withIntermediateDirectories: true)
        }
        if checkProject, !manager.isExecutableFile(atPath: executable.path) {
            throw TeXFileSystem.Failure(errorDescription: "latexmk is unavailable. Check the TeX folder in Settings.")
        }
        if configuration.bibliography {
            let biber = URL(fileURLWithPath: configuration.directory).appendingPathComponent("biber")
            if manager.isExecutableFile(atPath: biber.path) {
                let input = try FileHandle(forReadingFrom: biber); defer { try? input.close() }
                let magic = Array(try input.read(upToCount: 4) ?? Data())
                // Packed universal Biber uses an obsolete lipo option on some macOS releases.
                // Prepare only a build-local architecture slice. Never alter the TeX installation.
                if [[0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf], [0xbe, 0xba, 0xfe, 0xca], [0xbf, 0xba, 0xfe, 0xca]].contains(magic.map(Int.init)) {
                    #if arch(arm64)
                    let architecture = "arm64"
                    #else
                    let architecture = "x86_64"
                    #endif
                    let tools = output.appendingPathComponent("Tools").appendingPathComponent(UUID().uuidString)
                    try manager.createDirectory(at: tools, withIntermediateDirectories: true)
                    temporaryTools = tools
                    let slice = tools.appendingPathComponent("biber")
                    let status = try execute(URL(fileURLWithPath: "/usr/bin/lipo"), arguments: [biber.path, "-thin", architecture, "-o", slice.path], directory: source, environment: environment, log: handle, logURL: logURL, deadline: deadline)
                    if status == 0 {
                        environment["PATH"] = tools.path + ":" + environment["PATH"]!
                        try handle.write(contentsOf: Data("Biber: using a build-local \(architecture) copy. Installed TeX tools unchanged.\n".utf8))
                    }
                }
            }
        }
        let buildOptions = checkProject || usageReview ? ["-halt-on-error", "-recorder"] : ["-f"]
        let status = try execute(executable, arguments: (scratch ? ["-gg"] : []) + buildOptions + ["-norc", flag, configuration.bibliography ? "-bibtex" : "-bibtex-", "-interaction=nonstopmode", "-file-line-error", "-no-shell-escape", "-synctex=1", "-outdir=\(build.path)", "./" + main], directory: source, environment: environment, log: handle, logURL: logURL, deadline: deadline)
        if checkProject { return try assess(status) }
        var pdf = try? Data(contentsOf: pdfURL)
        if pdf == nil, engine == .xe {
            let xdv = build.appendingPathComponent(name + ".xdv")
            let converter = URL(fileURLWithPath: configuration.directory).appendingPathComponent("xdvipdfmx")
            if manager.fileExists(atPath: xdv.path), manager.isExecutableFile(atPath: converter.path) {
                try handle.write(contentsOf: Data("Preview: converting XeTeX output. Compilation errors remain in the log.\n".utf8))
                var previewEnvironment = environment
                previewEnvironment["shell_escape"] = "f"
                let converted = try execute(converter, arguments: ["-o", pdfURL.path, xdv.path], directory: source, environment: previewEnvironment, log: handle, logURL: logURL, deadline: deadline)
                if converted == 0 { pdf = try? Data(contentsOf: pdfURL) }
            }
        }
        let text = String(decoding: try Data(contentsOf: logURL), as: UTF8.self)
        return Result(pdf: pdf, log: String(text.suffix(150000)), output: pdfURL, success: status == 0 && pdf != nil, preview: preview)
    }
    private static func duplicateLabelKeys(in log: String) -> Set<String> {
        let pattern = #"(?m)^LaTeX Warning: Label [\x60']([^\r\n]+?)' multiply defined[.]?[ \t]*$"#
        let warnings = try! NSRegularExpression(pattern: pattern)
        let text = log as NSString
        return Set(warnings.matches(in: log, range: NSRange(location: 0, length: text.length)).map {
            text.substring(with: $0.range(at: 1))
        })
    }

    private static func labelFindings(_ keys: Set<String>, files: Set<String>, snapshot: URL) -> [TeXDiagnostic] {
        guard !keys.isEmpty else { return [] }
        var findings: [TeXDiagnostic] = [], located = Set<String>()
        for file in files.sorted() {
            let url = snapshot.appendingPathComponent(file)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4_000_000,
                  let source = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for label in TeXSourceTools.labelLines(in: source, named: keys) {
                located.insert(label.key)
                findings.append(.init(id: -1 - findings.count, severity: .warning,
                                      message: "Label “\(label.key)” is defined more than once.", file: file, line: label.line))
            }
        }
        for key in keys.subtracting(located).sorted() {
            findings.append(.init(id: -1 - findings.count, severity: .warning,
                                  message: "Label “\(key)” is defined more than once.", file: nil, line: nil))
        }
        return findings
    }

    func alternative(for files: [String], configuration: TeXConfiguration, buffers: [String: String], under root: URL = URL(fileURLWithPath: "/usr/local/texlive")) -> TeXInstallation? {
        guard !files.isEmpty, files.count <= 100 else { return nil }
        let program = TeXConfiguration.program(for: configuration.resolvedEngine(buffers: buffers, submissionCheck: false))
        let deadline = Date().addingTimeInterval(3)
        for installation in TeXInstallation.alternatives(excluding: configuration.directory, under: root) {
            guard Date() < deadline else { return nil }
            var candidate = configuration
            candidate.directory = installation.directory.path
            guard candidate.missingTools(buffers: buffers).isEmpty else { continue }
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = candidate.executablePath
            environment["MKTEXFMT"] = "0"; environment["MKTEXTFM"] = "0"
            do {
                let status = try execute(installation.directory.appendingPathComponent("kpsewhich"),
                    arguments: ["-progname=" + program, "-no-mktex=tfm", "-no-mktex=fmt", "--"] + files,
                    directory: installation.directory, environment: environment, log: .nullDevice, logURL: nil, deadline: deadline)
                if status == 0 { return installation }
            } catch { return nil }
        }
        return nil
    }
    private func execute(_ executable: URL, arguments: [String], directory: URL, environment: [String: String], log: FileHandle, logURL: URL?, deadline: Date) throws -> Int32 {
        let child = Process(); child.executableURL = executable; child.arguments = arguments; child.currentDirectoryURL = directory
        child.environment = environment; child.standardOutput = log; child.standardError = log
        lock.lock(); if cancelled { lock.unlock(); throw CancellationError() }; process = child
        do { try child.run(); lock.unlock() } catch { lock.unlock(); throw error }
        var nextOutput = Date.distantPast
        var timedOut = false
        while child.isRunning {
            if Date() >= nextOutput {
                if let logURL, let reader = try? FileHandle(forReadingFrom: logURL) {
                    if let length = try? reader.seekToEnd() { try? reader.seek(toOffset: length > 150000 ? length - 150000 : 0); if let data = try? reader.read(upToCount: 150000) { publish(String(decoding: data, as: UTF8.self)) } }
                    try? reader.close()
                }
                nextOutput = Date().addingTimeInterval(0.3)
            }
            if Date() > deadline { timedOut = true; stop(); Thread.sleep(forTimeInterval: 0.3); if child.isRunning { child.terminate() }; break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        child.waitUntilExit(); lock.lock(); let stopped = cancelled; process = nil; lock.unlock()
        if timedOut {
            let message = Failure.timeLimit.localizedDescription
            try log.write(contentsOf: Data(("\n! " + message + "\n").utf8))
            throw Failure.timeLimit
        }
        if stopped { throw CancellationError() }
        return child.terminationStatus
    }
}

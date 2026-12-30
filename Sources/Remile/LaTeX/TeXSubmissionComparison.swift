import PDFKit

/// Isolated checks of one captured revision leave the editor and project files untouched.
enum TeXSubmissionComparison {
    struct Row: Codable, Sendable {
        var state = "waiting"
        var detail = "Waiting"
        var log = ""
        var logPath: String? = nil
        var pdf: String? = nil
        var issue: TeXCompileJob.SubmissionIssue? = nil
        var labelFindings: [TeXDiagnostic] = []
        var anonymityFindings: [TeXDiagnostic] = []
        var firstPassCitationFindings: [TeXDiagnostic]? = nil
        var firstPassReferenceFindings: [TeXDiagnostic]? = nil

        func findings() -> [TeXDiagnostic] {
            switch issue {
            case .compiler:
                let errors = TeXDiagnostics.parse(log).filter {
                    $0.severity == .error && !$0.message.hasPrefix("Submission check failed:")
                }
                return TeXDiagnostics.displayed(errors)
            case .bibliography, .unresolved:
                let unresolved = TeXDiagnostics.parse(log).filter { entry in
                    guard entry.severity == .warning else { return false }
                    let message = entry.displayMessage.lowercased()
                    return message.contains("undefined") && (
                        message.hasPrefix("citation ") || message.hasPrefix("reference ")
                        || message.contains(": citation ") || message.contains(": reference ")
                    )
                }
                return unresolved + labelFindings
            case .duplicateLabels:
                return labelFindings
            default:
                return anonymityFindings
            }
        }
    }
    struct Bundle: Sendable {
        let main: String; let file: String; let support: String; let files: [String: String]
        let firstPassReferenceFindings: [TeXDiagnostic]
        let firstPassPDFMatches: Bool?
    }
    struct Result: Sendable {
        let rows: [Row]
        let embedded: String?
        var bundle: Bundle? = nil
        var bundleIssue: String? = nil
        var verificationLog: String? = nil
    }
    static func run(root: URL, main: String, buffers: [String: String], configuration: TeXConfiguration, output: URL, job: TeXCompileJob, compareEmbedded: Bool = true, anonymousReview: Bool = false, progress: @escaping @Sendable (Int, Row) -> Void = { _, _ in }) throws -> Result {
        func checked(_ result: TeXCompileJob.Result, directory: String, engine: String = "pdfLaTeX") throws -> Row {
            let detail: String
            switch result.submissionIssue {
            case .compiler: detail = "\(engine) stopped with an error."
            case .bibliography: detail = "The bibliography could not be resolved."
            case .unresolved: detail = "Some citations or cross-references did not resolve."
            case .duplicateLabels: detail = "Cross-reference labels are defined more than once."
            case .incomplete: detail = "The check did not produce a complete build."
            case .externalSource: detail = "The build read a file outside the project copy. Use a project-relative path."
            case nil:
                detail = result.usedSuppliedBibliography ? "Compiles with the supplied .bbl." : "Compiles with the current files."
            }
            let folder = output.appendingPathComponent(directory)
            var row = Row(state: result.success ? "passed" : "failed", detail: detail, log: result.log,
                          logPath: folder.appendingPathComponent("compiler.log").path,
                          pdf: result.success ? result.output.path : nil, issue: result.submissionIssue,
                          labelFindings: result.labelFindings)
            if let firstPassLog = result.firstPassLog {
                let firstPassFindings = TeXDiagnostics.parse(firstPassLog)
                row.firstPassCitationFindings = firstPassFindings.filter {
                    let message = $0.message.lowercased()
                    return $0.severity == .warning && message.contains("citation") && message.contains("undefined")
                }
                row.firstPassReferenceFindings = firstPassFindings.filter {
                    let message = $0.message.lowercased()
                    return $0.severity == .warning && message.contains("reference ") && message.contains("undefined")
                }
            }
            guard anonymousReview, result.success else { return row }
            try job.checkCancellation()
            guard let data = result.pdf, let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else {
                row.state = "failed"
                row.detail = "Couldn’t read the compiled PDF."
                return row
            }
            row.anonymityFindings = try TeXAnonymityCheck.findings(in: document, snapshot: folder.appendingPathComponent("Source"),
                                                                  compiledSources: result.compiledSources, job: job)
            try job.checkCancellation()
            if row.anonymityFindings.isEmpty {
                row.detail = "No author details detected."
            } else {
                row.state = "review"
                row.detail = "Review author details."
            }
            return row
        }
        if !compareEmbedded {
            let engine = configuration.resolvedEngine(buffers: buffers, submissionCheck: false).rawValue
            progress(0, Row(state: "running", detail: "Preparing source…"))
            let current = try job.run(root: root, main: main, buffers: buffers, configuration: configuration,
                                      output: output.appendingPathComponent("Current"), checkProject: true, collectCompiledSources: anonymousReview,
                                      prepared: { progress(0, Row(state: "running", detail: "Checking current source…")) })
            let result = Result(rows: [try checked(current, directory: "Current", engine: engine),
                                       Row(state: "skipped", detail: "Checked current project files.")], embedded: nil)
            try job.checkCancellation()
            return result
        }
        guard configuration.missingTools(buffers: buffers, submissionCheck: true).isEmpty else {
            throw TeXFileSystem.Failure(errorDescription: "pdfLaTeX is unavailable. Check the TeX folder in Settings.")
        }
        progress(0, Row(state: "running", detail: "Preparing source…"))
        let current = try job.run(root: root, main: main, buffers: buffers, configuration: configuration, output: output.appendingPathComponent("Current"), submissionCheck: true, collectCompiledSources: anonymousReview,
                                  prepared: { progress(0, Row(state: "running", detail: "Checking current source…")) })
        let first = try checked(current, directory: "Current")
        guard let source = buffers[main] else { throw CocoaError(.fileReadUnknown) }
        let recovered = try? TeXSourceTools.restoreBibliography(source)
        let submissionSource = recovered?.source ?? source
        let probe = "\\begin{thebibliography}{1}\n\\end{thebibliography}"
        var embeddingError: Error?
        do { _ = try TeXSourceTools.inlineBibliography(submissionSource, bbl: probe) }
        catch { embeddingError = error }
        progress(0, first)
        if let embeddingError {
            var second = Row(state: "unavailable", detail: embeddingError.localizedDescription)
            if current.success {
                second = first
                if !anonymousReview { second.detail = "Passed — no embedding needed" }
            }
            progress(1, second); try job.checkCancellation(); return Result(rows: [first, second], embedded: nil)
        }
        progress(1, Row(state: "running", detail: "Preparing bibliography…"))
        var normalConfiguration = configuration
        normalConfiguration.engine = .pdf
        normalConfiguration.bibliography = true
        let normal = try job.run(root: root, main: main, buffers: buffers, configuration: normalConfiguration, output: output.appendingPathComponent("Prepare"), scratch: true)
        guard normal.success else {
            let second = Row(state: "failed", detail: "Could not prepare bibliography — see log", log: normal.log, logPath: output.appendingPathComponent("Prepare/compiler.log").path)
            progress(1, second); try job.checkCancellation(); return Result(rows: [first, second], embedded: nil)
        }
        let bbl = normal.output.deletingPathExtension().appendingPathExtension("bbl")
        let embedded: String
        let bibliography: String
        do {
            bibliography = try recovered?.bibliography ?? String(contentsOf: bbl, encoding: .utf8)
            embedded = recovered == nil ? try TeXSourceTools.inlineBibliography(source, bbl: bibliography) : source
        }
        catch {
            let second = Row(state: "unavailable", detail: error.localizedDescription, log: normal.log, logPath: output.appendingPathComponent("Prepare/compiler.log").path)
            progress(1, second); try job.checkCancellation(); return Result(rows: [first, second], embedded: nil)
        }
        progress(1, Row(state: "running", detail: "Checking embedded source…"))
        var hypothetical = buffers; hypothetical[main] = embedded
        let result = try recovered == nil
            ? job.run(root: root, main: main, buffers: hypothetical, configuration: configuration, output: output.appendingPathComponent("Embedded"), submissionCheck: true, collectCompiledSources: anonymousReview)
            : current
        let second = try checked(result, directory: recovered == nil ? "Embedded" : "Current"); progress(1, second)
        try job.checkCancellation()
        var comparison = Result(rows: [first, second], embedded: recovered == nil ? embedded : nil)
        guard normal.success, let normalPDF = normal.pdf,
              let normalText = PDFDocument(data: normalPDF)?.string,
              !normalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !TeXDiagnostics.parse(normal.log).contains(where: {
                  $0.severity == .warning && $0.message.lowercased().contains("citation") && $0.message.lowercased().contains("undefined")
              }) else {
            comparison.bundleIssue = "The normal build did not produce a readable PDF with resolved citations."
            try job.checkCancellation()
            return comparison
        }
        try job.checkCancellation()
        let aux = normal.output.deletingPathExtension().appendingPathExtension("aux")
        let occupied = Set(buffers.keys.map { $0.lowercased() }).union(((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).map { $0.lowercased() })
        guard let file = (0..<100).map({ $0 == 0 ? "remile-submission.tex" : "remile-submission-\($0).tex" }).first(where: { !occupied.contains($0.lowercased()) }),
              let auxText = try? String(contentsOf: aux, encoding: .utf8) else {
            comparison.bundleIssue = "A safe submission filename or generated bibliography was unavailable."
            try job.checkCancellation()
            return comparison
        }
        let candidate: (main: String, support: String)
        do { candidate = try TeXSourceTools.submissionBibliography(submissionSource, bbl: bibliography, aux: auxText, file: file) }
        catch {
            comparison.bundleIssue = error.localizedDescription
            try job.checkCancellation()
            return comparison
        }
        progress(1, Row(state: "running", detail: "Checking the submission copy…"))
        var prepared = buffers; prepared[main] = candidate.main; prepared[file] = candidate.support
        let verified = try job.run(root: root, main: main, buffers: prepared, configuration: configuration,
                                   output: output.appendingPathComponent("SubmissionCopy"), submissionCheck: true,
                                   captureFirstPassText: true)
        comparison.verificationLog = verified.log
        let firstWarnings = verified.firstPassLog.map { log in
            TeXDiagnostics.parse(log).contains {
                $0.severity == .warning && $0.message.lowercased().contains("citation") && $0.message.lowercased().contains("undefined")
            }
        }
        if verified.success, firstWarnings == false, let pdf = verified.pdf,
           PDFDocument(data: pdf)?.string == normalText {
            let files = try TeXSourceSnapshot.manifest(at: output.appendingPathComponent("SubmissionCopy/Source"))
            let references = TeXDiagnostics.parse(verified.firstPassLog ?? "").filter {
                let message = $0.message.lowercased()
                return $0.severity == .warning && message.contains("reference ") && message.contains("undefined")
            }
            comparison.bundle = Bundle(main: candidate.main, file: file, support: candidate.support, files: files,
                                       firstPassReferenceFindings: references,
                                       firstPassPDFMatches: verified.firstPassPDFText.map { $0 == normalText })
        } else {
            comparison.bundleIssue = "The submission copy could not be verified against the normal build. Review the references manually."
        }
        progress(1, second)
        try job.checkCancellation()
        return comparison
    }
}

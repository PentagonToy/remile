import PDFKit

let base = URL(fileURLWithPath: CommandLine.arguments[1]), manager = FileManager.default
try manager.createDirectory(at: base, withIntermediateDirectories: true)
let root = base.appendingPathComponent("fixture")
try manager.createDirectory(at: root, withIntermediateDirectories: true)
let source = "\\documentclass{article}\n\\begin{document}\nReference test \\cite{demo}.\n\\bibliographystyle{plain}\n\\bibliography{refs}\n\\end{document}\n"
let bib = "@book{demo, author={Example, Alice}, title={Reference Test Book}, year={2020}, publisher={Example Press}}"
try source.write(to: root.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
try bib.write(to: root.appendingPathComponent("refs.bib"), atomically: true, encoding: .utf8)
try "stale".write(to: root.appendingPathComponent("stale.aux"), atomically: true, encoding: .utf8)
let configuration = TeXConfiguration(directory: "/Library/TeX/texbin", engine: .pdf)
let normal = try TeXCompileJob().run(root: root, main: "main.tex", buffers: ["main.tex": source], configuration: configuration, output: base.appendingPathComponent("normal"))
precondition(normal.success)
let recoverable = source.replacingOccurrences(of: "\\cite{demo}.", with: "\\cite{demo}. \\UndefinedPreviewControl")
let recoverableBuffers = ["main.tex": recoverable, "refs.bib": bib]
let preview = try TeXCompileJob().run(root: root, main: "main.tex", buffers: recoverableBuffers, configuration: configuration, output: base.appendingPathComponent("error-preview"))
let previewText = preview.pdf.flatMap { PDFDocument(data: $0)?.string }
precondition(!preview.success && preview.log.contains("Undefined control sequence"))
precondition(previewText?.contains("Reference Test Book") == true && previewText?.contains("[?]") == false)
let strict = try TeXCompileJob().run(root: root, main: "main.tex", buffers: recoverableBuffers, configuration: configuration, output: base.appendingPathComponent("error-check"), checkProject: true)
precondition(!strict.success && strict.pdf == nil && strict.submissionIssue == .compiler)
print("Passed error preview: bibliography completes, PDF remains available, and the submission check still fails")
let bbl = try String(contentsOf: normal.output.deletingPathExtension().appendingPathExtension("bbl"), encoding: .utf8)
let aux = try String(contentsOf: normal.output.deletingPathExtension().appendingPathExtension("aux"), encoding: .utf8)
let bundle = try TeXSourceTools.submissionBibliography(source, bbl: bbl, aux: aux, file: "remile-submission.tex")
let bundleBuffers = ["main.tex": bundle.main, "remile-submission.tex": bundle.support]
let bundleResult = try TeXSubmissionComparison.run(root: root, main: "main.tex", buffers: bundleBuffers,
                                                    configuration: configuration, output: base.appendingPathComponent("single-pass-bundle"), job: TeXCompileJob())
precondition(bundleResult.rows[0].state == "passed" && bundleResult.rows[0].firstPassCitationFindings?.isEmpty == true,
             "The generated support file must resolve citations in the first pass")
precondition(bundle.main.contains("\\input{remile-submission.tex}") && !bundle.main.contains("\\bibitem"))
precondition((try? TeXSourceTools.submissionBibliography(source, bbl: bbl, aux: aux.replacingOccurrences(of: "\\bibcite{demo}", with: "\\bibcite{other}"), file: "remile-submission.tex")) == nil)
precondition((try? TeXSourceTools.submissionBibliography(source, bbl: bbl, aux: aux.replacingOccurrences(of: "{demo}{1}", with: "{demo}{{Example}{2020}{{Example}}{{}}}"), file: "remile-submission.tex")) == nil,
             "Do not guess labels for an unsupported author-year bibliography")
precondition((try? TeXSourceTools.submissionBibliography(source, bbl: bbl, aux: aux + "\n\\bibcite{demo}{1}\n", file: "remile-submission.tex")) == nil,
             "Duplicate labels must not produce a submission copy")
try bbl.write(to: root.appendingPathComponent("main.bbl"), atomically: true, encoding: .utf8)
let rejected = try TeXCompileJob().run(root: root, main: "main.tex", buffers: ["main.tex": source, "refs.bib": bib], configuration: configuration, output: base.appendingPathComponent("unembedded"), submissionCheck: true)
precondition(!rejected.success && rejected.log.contains("Unresolved citations"))
for path in ["refs.bib", "main.bbl", "stale.aux"] { precondition(!manager.fileExists(atPath: base.appendingPathComponent("unembedded/Source/" + path).path)) }
let embedded = try TeXSourceTools.inlineBibliography(source, bbl: bbl)
precondition(embedded.contains("\\begin{thebibliography}") && !embedded.contains("\\bibliography{") && !embedded.contains("\\bibliographystyle{"))
var alternateConfiguration = configuration
alternateConfiguration.engine = .xe
let passed = try TeXCompileJob().run(root: root, main: "main.tex", buffers: ["main.tex": embedded], configuration: alternateConfiguration, output: base.appendingPathComponent("embedded"), submissionCheck: true)
precondition(passed.success && passed.log.contains("Submission check passed") && passed.log.contains("This is pdfTeX"))
let document = PDFDocument(data: passed.pdf!)!
precondition(document.pageCount == 1 && document.string?.contains("Reference Test Book") == true && document.string?.contains("[?]") == false)
let external = source.replacingOccurrences(of: "\\bibliography{refs}", with: "\\input{" + normal.output.deletingPathExtension().appendingPathExtension("bbl").path + "}")
let escaped = try TeXCompileJob().run(root: root, main: "main.tex", buffers: ["main.tex": external], configuration: configuration, output: base.appendingPathComponent("external-bbl"), submissionCheck: true)
precondition(!escaped.success && escaped.log.contains("A bibliography file was read"))
let original = try String(contentsOf: root.appendingPathComponent("main.tex"), encoding: .utf8)
precondition(original == source)
let noCite = source.replacingOccurrences(of: "Reference test \\cite{demo}.", with: "\\nocite{*}")
let missingList = try TeXCompileJob().run(root: root, main: "main.tex", buffers: ["main.tex": noCite], configuration: configuration, output: base.appendingPathComponent("nocite-missing-list"), submissionCheck: true)
precondition(!missingList.success)
print("Passed submission checks: normal BibTeX build, unembedded failure, cache/bibliography exclusion, embedding round trip, resolved PDF references and external-bbl rejection")

alternateConfiguration.engine = .lua
let asset = root.appendingPathComponent("figure.dat")
try Data([0, 1, 2, 3]).write(to: asset)
let comparison = try TeXSubmissionComparison.run(root: root, main: "main.tex", buffers: ["main.tex": source, "refs.bib": bib], configuration: alternateConfiguration, output: base.appendingPathComponent("comparison"), job: TeXCompileJob())
precondition(comparison.rows.map(\.state) == ["failed", "passed"])
precondition(comparison.rows[1].firstPassCitationFindings?.isEmpty == false,
             "A final-pass success must not hide unresolved first-pass citations")
precondition(comparison.embedded?.contains("\\begin{thebibliography}") == true)
precondition(comparison.bundle?.main.contains("\\input{remile-submission.tex}") == true,
             "Offer a submission copy only after first-pass and PDF checks succeed")
precondition(comparison.bundle?.firstPassReferenceFindings.isEmpty == true,
             "A source without cross-references must not report a first-pass warning")
precondition(comparison.bundle?.firstPassPDFMatches == true,
             "A simple verified submission copy must match the normal PDF text on the first pass")
let forwardReference = source.replacingOccurrences(of: "Reference test", with: "See Section \\ref{sec:later}. Reference test")
    .replacingOccurrences(of: "\\end{document}", with: "\\section{Later}\\label{sec:later}\n\\end{document}")
let crossReference = try TeXSubmissionComparison.run(root: root, main: "main.tex", buffers: ["main.tex": forwardReference, "refs.bib": bib],
                                                      configuration: configuration, output: base.appendingPathComponent("first-pass-cross-reference"), job: TeXCompileJob())
precondition(crossReference.bundle?.firstPassReferenceFindings.isEmpty == false,
             "A verified final PDF must retain first-pass cross-reference warnings")
precondition(crossReference.bundle?.firstPassPDFMatches == false,
             "The first PDF must be compared before later passes resolve the reference")
precondition(comparison.verificationLog?.contains("Submission check passed") == true,
             "Keep the submission copy log after its temporary build is removed")
let badStyle = source.replacingOccurrences(of: "\\bibliographystyle{plain}", with: "\\bibliographystyle{remile-missing-style}")
let failedPreparation = try TeXSubmissionComparison.run(root: root, main: "main.tex", buffers: ["main.tex": badStyle, "refs.bib": bib],
                                                         configuration: configuration, output: base.appendingPathComponent("failed-preparation"), job: TeXCompileJob())
precondition(failedPreparation.rows[1].state == "failed" && failedPreparation.rows[1].log.contains("remile-missing-style"),
             "Keep the failed preparation log for the reference check")
let finalStop = TeXCompileJob()
let finalStopOutput = base.appendingPathComponent("stop-at-report")
do {
    _ = try TeXSubmissionComparison.run(root: root, main: "main.tex", buffers: ["main.tex": source, "refs.bib": bib],
                                        configuration: configuration, output: finalStopOutput, job: finalStop) { index, row in
        if index == 1, row.state == "passed", manager.fileExists(atPath: finalStopOutput.appendingPathComponent("SubmissionCopy/Source").path) {
            finalStop.stop()
        }
    }
    preconditionFailure("Stopping at the final report must not publish a successful result")
} catch is CancellationError {
    // The last progress update must still honour Stop.
}
if let verified = comparison.bundle {
    let zip = base.appendingPathComponent("submission.zip")
    let exportBuffers = ["main.tex": verified.main, verified.file: verified.support]
    try Data([0, 1, 2, 4]).write(to: asset)
    let staleZip = base.appendingPathComponent("stale-submission.zip")
    do {
        try TeXSourceSnapshot.export(root: root, buffers: exportBuffers, to: staleZip, mode: .embeddedCheck, expectedFiles: verified.files)
        preconditionFailure("An externally changed asset must invalidate the verified submission copy")
    } catch { precondition(!manager.fileExists(atPath: staleZip.path)) }
    try Data([0, 1, 2, 3]).write(to: asset)
    try TeXSourceSnapshot.export(root: root, buffers: exportBuffers, to: zip, mode: .embeddedCheck, expectedFiles: verified.files)
    let unpack = base.appendingPathComponent("submission-unpacked")
    try manager.createDirectory(at: unpack, withIntermediateDirectories: true)
    let unzip = Process(); unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    unzip.arguments = ["-x", "-k", zip.path, unpack.path]
    try unzip.run(); unzip.waitUntilExit()
    precondition(unzip.terminationStatus == 0)
    let exported = unpack.appendingPathComponent(root.lastPathComponent)
    precondition(manager.fileExists(atPath: exported.appendingPathComponent(verified.file).path))
    precondition(!manager.fileExists(atPath: exported.appendingPathComponent("refs.bib").path))
    precondition(!manager.fileExists(atPath: exported.appendingPathComponent("main.bbl").path))
    let originalSource = try String(contentsOf: root.appendingPathComponent("main.tex"), encoding: .utf8)
    precondition(originalSource == source)
}
let existingSupport = root.appendingPathComponent("REMILE-SUBMISSION.TEX")
try "User file".write(to: existingSupport, atomically: true, encoding: .utf8)
let collision = try TeXSubmissionComparison.run(root: root, main: "main.tex", buffers: ["main.tex": source, "refs.bib": bib], configuration: configuration, output: base.appendingPathComponent("support-collision"), job: TeXCompileJob())
precondition(collision.bundle?.file == "remile-submission-1.tex")
let existingText = try String(contentsOf: existingSupport, encoding: .utf8)
precondition(existingText == "User file")
try manager.removeItem(at: existingSupport)
precondition(comparison.rows.allSatisfy { $0.logPath != nil && !$0.log.isEmpty })
let preparationLog = try String(contentsOf: base.appendingPathComponent("comparison/Prepare/compiler.log"), encoding: .utf8)
precondition(preparationLog.contains("This is pdfTeX"))
let untouched = try String(contentsOf: root.appendingPathComponent("main.tex"), encoding: .utf8)
precondition(untouched == source)
let alreadyInline = try TeXSubmissionComparison.run(root: root, main: "main.tex", buffers: ["main.tex": embedded], configuration: configuration, output: base.appendingPathComponent("already-inline"), job: TeXCompileJob())
precondition(alreadyInline.rows.map(\.state) == ["passed", "passed"] && alreadyInline.embedded == nil)
precondition(alreadyInline.rows[0].firstPassCitationFindings?.isEmpty == false)
let preloaded = embedded.replacingOccurrences(of: "\\begin{document}", with: #"""
\begin{document}
\makeatletter
\@ifundefined{b@demo}{\global\@namedef{b@demo}{1}}{}
\makeatother
"""#)
let preloadedReview = try TeXSubmissionComparison.run(root: root, main: "main.tex", buffers: ["main.tex": preloaded], configuration: configuration, output: base.appendingPathComponent("first-pass-preloaded"), job: TeXCompileJob())
precondition(preloadedReview.rows[0].state == "passed" && preloadedReview.rows[0].firstPassCitationFindings?.isEmpty == true,
             "A verified preloaded citation must be distinguished from an unresolved first pass")
print("Passed two-result comparison: current failure, embedded success, per-row logs, unchanged originals and already-inline source")

let recorded = try TeXSourceTools.inlineBibliography(source, bbl: bbl, keepOrigin: true)
let recordedOutput = try TeXCompileJob().run(root: root, main: "main.tex", buffers: ["main.tex": recorded], configuration: configuration, output: base.appendingPathComponent("recorded"), submissionCheck: true)
precondition(recordedOutput.success)
let embeddedRoot = base.appendingPathComponent("writing-tools-embedded")
try manager.createDirectory(at: embeddedRoot, withIntermediateDirectories: true)
let embeddedEdited = recorded.replacingOccurrences(of: "Reference test", with: "Later writing edit")
try embeddedEdited.write(to: embeddedRoot.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
let embeddedComparison = try TeXSubmissionComparison.run(root: embeddedRoot, main: "main.tex", buffers: ["main.tex": embeddedEdited],
                                                          configuration: configuration, output: base.appendingPathComponent("writing-tools-submission"), job: TeXCompileJob())
precondition(embeddedComparison.rows[0].firstPassCitationFindings?.isEmpty == false)
precondition(embeddedComparison.bundle?.main.contains("Later writing edit") == true && embeddedComparison.bundle?.support.contains("\\bibitem{demo}") == true,
             "Writing tools' embedded bibliography must produce a verified first-pass submission copy without the original .bib")
precondition(embeddedComparison.verificationLog?.contains("Submission check passed") == true)
if let verified = embeddedComparison.bundle {
    let zip = base.appendingPathComponent("writing-tools-submission.zip")
    try TeXSourceSnapshot.export(root: embeddedRoot, buffers: ["main.tex": verified.main, verified.file: verified.support],
                                 to: zip, mode: .embeddedCheck, expectedFiles: verified.files)
    let unpack = base.appendingPathComponent("writing-tools-unpacked")
    try manager.createDirectory(at: unpack, withIntermediateDirectories: true)
    let unzip = Process(); unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    unzip.arguments = ["-x", "-k", zip.path, unpack.path]
    try unzip.run(); unzip.waitUntilExit()
    precondition(unzip.terminationStatus == 0)
    let exported = unpack.appendingPathComponent(embeddedRoot.lastPathComponent)
    let check = try TeXCompileJob().run(root: exported, main: "main.tex", buffers: [:], configuration: configuration,
                                        output: base.appendingPathComponent("writing-tools-exported-check"), submissionCheck: true)
    precondition(check.success && check.firstPassLog.map { !TeXDiagnostics.parse($0).contains { $0.severity == .warning && $0.message.lowercased().contains("citation") && $0.message.lowercased().contains("undefined") } } == true,
                 "The exported archive must also resolve citations on its first pass")
}
let embeddedOriginal = try String(contentsOf: embeddedRoot.appendingPathComponent("main.tex"), encoding: .utf8)
precondition(embeddedOriginal == embeddedEdited,
             "Preparing the submission copy must not change the embedded project")
let restored = try TeXSourceTools.restoreBibliography(recorded)
precondition(restored.source == source && restored.references == ["refs.bib"])
let laterEdit = recorded.replacingOccurrences(of: "Reference test", with: "Later edit")
let restoredLaterEdit = try TeXSourceTools.restoreBibliography(laterEdit)
precondition(restoredLaterEdit.source == source.replacingOccurrences(of: "Reference test", with: "Later edit"))
let cleaned = try TeXSourceTools.removingAuthorNotes(recorded + "% Delete this note\n")
precondition(cleaned.source == recorded && cleaned.count == 1)
let altered = recorded.replacingOccurrences(of: "\\bibitem{demo}", with: "\\bibitem{changed}")
let missingStyle = recorded.split(separator: "\n", omittingEmptySubsequences: false)
    .filter { !$0.hasPrefix("% remile-bib:v1 style ") }.joined(separator: "\n")
for unavailable in [altered, missingStyle, embedded] {
    precondition((try? TeXSourceTools.restoreBibliography(unavailable)) == nil)
}
let recompiled = try TeXCompileJob().run(root: root, main: "main.tex", buffers: ["main.tex": restored.source, "refs.bib": bib], configuration: configuration, output: base.appendingPathComponent("restored"))
precondition(recompiled.success)
print("Passed reversible embedding: checked PDF, exact restore, later edits, note cleanup and changed-block rejection")

let currentRoot = base.appendingPathComponent("current-fixture")
try manager.createDirectory(at: currentRoot, withIntermediateDirectories: true)
try source.write(to: currentRoot.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
try bib.write(to: currentRoot.appendingPathComponent("refs.bib"), atomically: true, encoding: .utf8)
try "stale".write(to: currentRoot.appendingPathComponent("main.aux"), atomically: true, encoding: .utf8)
try "fixture".write(to: currentRoot.appendingPathComponent("support.bst"), atomically: true, encoding: .utf8)
func checkCurrent(_ label: String, source: String, configuration: TeXConfiguration = configuration,
                  anonymousReview: Bool = false) throws -> TeXSubmissionComparison.Row {
    let output = base.appendingPathComponent(label)
    let result = try TeXSubmissionComparison.run(root: currentRoot, main: "main.tex", buffers: ["main.tex": source, "refs.bib": bib],
                                                  configuration: configuration, output: output, job: TeXCompileJob(),
                                                  compareEmbedded: false, anonymousReview: anonymousReview)
    precondition(result.rows[1].state == "skipped" && result.embedded == nil)
    let snapshot = output.appendingPathComponent("Current/Source")
    precondition(manager.fileExists(atPath: snapshot.appendingPathComponent("refs.bib").path))
    precondition(manager.fileExists(atPath: snapshot.appendingPathComponent("support.bst").path))
    precondition(!manager.fileExists(atPath: snapshot.appendingPathComponent("main.aux").path))
    return result.rows[0]
}
let single = try checkCurrent("current-only", source: source)
precondition(single.state == "passed", single.log)
precondition(single.findings().isEmpty)

let reviewSource = #"""
\documentclass{article}
\usepackage[pdfauthor={Sample Metadata}]{hyperref}
\title{Review Fixture}
\input{authors}
\begin{document}
\maketitle
Review contact \texttt{mine@example.org}.
Another name visible in the paper is Inactive Writer.
\end{document}
"""#
let reviewAuthorFile = currentRoot.appendingPathComponent("authors.tex")
try #"""
% \author{Inactive Writer}
\author{Mina Review}
"""#.write(to: reviewAuthorFile, atomically: true, encoding: .utf8)
try #"\author{Inactive Writer}"#.write(to: currentRoot.appendingPathComponent("unused.tex"), atomically: true, encoding: .utf8)
let standardReview = try checkCurrent("review-standard", source: reviewSource)
precondition(standardReview.state == "passed" && standardReview.findings().isEmpty, standardReview.log)
let privateReview = try checkCurrent("review-anonymous", source: reviewSource, anonymousReview: true)
let privateFindings = privateReview.findings()
precondition(privateReview.state == "review" && privateFindings.count == 3, "\(privateFindings)\n\(privateReview.log)")
precondition(privateFindings[0].message == "Author in PDF metadata." && privateFindings[1].message == "Email address on page 1.")
precondition(privateFindings[2].file == "authors.tex" && privateFindings[2].line == 2)
precondition(privateFindings.allSatisfy {
    !$0.message.contains("Mina") && !$0.message.contains("Sample") && !$0.message.contains("@")
})
try #"\author{Anonymous Authors}"#.write(to: reviewAuthorFile, atomically: true, encoding: .utf8)
let anonymousSource = reviewSource.replacingOccurrences(of: "Sample Metadata", with: "Anonymous Authors")
    .replacingOccurrences(of: #" \texttt{mine@example.org}"#, with: "")
let anonymous = try checkCurrent("review-clean", source: anonymousSource, anonymousReview: true)
precondition(anonymous.state == "passed" && anonymous.findings().isEmpty, anonymous.log)

try """
<x:xmpmeta xmlns:x="adobe:ns:meta/">
  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">
      <dc:creator><rdf:Seq><rdf:li>Metadata Writer</rdf:li></rdf:Seq></dc:creator>
    </rdf:Description>
  </rdf:RDF>
</x:xmpmeta>
""".write(to: currentRoot.appendingPathComponent("metadata.xmp"), atomically: true, encoding: .utf8)
let xmpSource = #"""
\documentclass{article}
\immediate\pdfobj stream attr {/Type /Metadata /Subtype /XML} file {metadata.xmp}
\pdfcatalog{/Metadata \the\pdflastobj\space 0 R}
\begin{document}
Metadata-only fixture.
\end{document}
"""#
let embeddedReview = try TeXSubmissionComparison.run(root: currentRoot, main: "main.tex", buffers: ["main.tex": xmpSource],
                                                      configuration: configuration, output: base.appendingPathComponent("review-xmp"),
                                                      job: TeXCompileJob(), anonymousReview: true)
precondition(embeddedReview.rows.map(\.state) == ["review", "review"], "\(embeddedReview.rows[0].log)")
precondition(embeddedReview.rows.allSatisfy { $0.findings().map(\.message) == ["Author in PDF metadata."] })
print("Passed anonymous review: PDF Info and XMP authors, first-page email, included author source, and anonymous placeholders")
let biblatexSource = """
\\documentclass{article}
\\usepackage[backend=bibtex]{biblatex}
\\addbibresource{refs.bib}
\\begin{document}
\\cite{demo}
\\printbibliography
\\end{document}
"""
let biblatex = try checkCurrent("biblatex", source: biblatexSource)
precondition(biblatex.state == "passed", biblatex.log)
let invalid = source.replacingOccurrences(of: "Reference test", with: "\\notACommand")
let failed = try checkCurrent("syntax-error", source: invalid)
precondition(failed.issue == .compiler && failed.log.contains("Undefined control sequence"), failed.log)
precondition(failed.findings().first?.file == "./main.tex" && failed.findings().first?.line == 3, failed.log)
let supplied = currentRoot.appendingPathComponent("main.bbl")
try bbl.write(to: supplied, atomically: true, encoding: .utf8)
let packaged = try checkCurrent("supplied-bbl", source: source)
precondition(packaged.state == "passed" && packaged.detail.contains("supplied .bbl"), packaged.log)
precondition(packaged.log.contains("without a bibliography processor") && !packaged.log.contains("applying rule 'bibtex"))
let changedCitation = source.replacingOccurrences(of: "\\cite{demo}", with: "\\cite{missing}")
let stale = try checkCurrent("stale-bbl", source: changedCitation)
precondition(stale.issue == .unresolved && !stale.log.contains("applying rule 'bibtex"), stale.log)
let citationFindings = stale.findings()
precondition(citationFindings.count == 1 && citationFindings[0].file == "./main.tex" && citationFindings[0].line == 3, stale.log)
let chapters = currentRoot.appendingPathComponent("chapters")
try manager.createDirectory(at: chapters, withIntermediateDirectories: true)
try "First line.\nSee \\ref{missing-label}.\n".write(to: chapters.appendingPathComponent("notes.tex"), atomically: true, encoding: .utf8)
let missingReference = try checkCurrent("missing-reference", source: source.replacingOccurrences(of: "Reference test", with: "\\input{chapters/notes}"))
let referenceFindings = missingReference.findings()
precondition(missingReference.issue == .unresolved && referenceFindings.count == 1, missingReference.log)
precondition(referenceFindings[0].file == "./chapters/notes.tex" && referenceFindings[0].line == 2, missingReference.log)
try manager.moveItem(at: supplied, to: currentRoot.appendingPathComponent("unrelated.bbl"))
let unused = try checkCurrent("unused-bbl", source: source)
precondition(unused.state == "passed", unused.log)
let duplicateSource = """
\\documentclass{article}
\\begin{document}
\\section{First}\\label{sec:shared}
\\input{chapters/notes}
See Section~\\ref{sec:shared}.
\\end{document}
"""
let chapter = chapters.appendingPathComponent("notes.tex")
try """
% \\label{sec:shared}
\\section{Second}\\label{sec:shared}
\\verb|\\label{sec:shared}|
""".write(to: chapter, atomically: true, encoding: .utf8)
try "\\label{sec:shared}".write(to: chapters.appendingPathComponent("unused.tex"), atomically: true, encoding: .utf8)
let duplicate = try checkCurrent("duplicate-labels", source: duplicateSource)
precondition(duplicate.issue == .duplicateLabels && duplicate.state == "failed", duplicate.log)
let labelFindings = duplicate.findings()
precondition(labelFindings.map(\.file) == ["chapters/notes.tex", "main.tex"], duplicate.log)
precondition(labelFindings.map(\.line) == [2, 3], duplicate.log)
precondition(labelFindings.allSatisfy { $0.displayMessage.contains("sec:shared") })
let duplicatesAndUndefined = try checkCurrent("duplicate-and-undefined",
                                              source: duplicateSource.replacingOccurrences(of: "\\ref{sec:shared}", with: "\\ref{sec:missing}"))
precondition(duplicatesAndUndefined.issue == .unresolved && duplicatesAndUndefined.findings().count == 3, duplicatesAndUndefined.log)
try "\\section{Second}\\label{sec:second}".write(to: chapter, atomically: true, encoding: .utf8)
let corrected = try checkCurrent("corrected-labels", source: duplicateSource)
precondition(corrected.state == "passed" && corrected.findings().isEmpty, corrected.log)
let escapedCurrent = try checkCurrent("current-external-bbl", source: external)
precondition(escapedCurrent.issue == .externalSource, escapedCurrent.log)
let afterChecks = try String(contentsOf: currentRoot.appendingPathComponent("main.tex"), encoding: .utf8)
precondition(afterChecks == source)
print("Passed current-file checks: bibliography, syntax errors, duplicate labels, unresolved references, and clean snapshots")

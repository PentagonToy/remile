import AppKit
import SwiftUI
import PDFKit
import CoreText

@_cdecl("__isPlatformVersionAtLeast")
public func citationHostVersion(_ a: Int32, _ b: Int32, _ c: Int32) -> Int32 { ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: Int(a), minorVersion: Int(b), patchVersion: Int(c))) ? 1 : 0 }
@MainActor final class SearchPreviewFixtureState: ObservableObject {
    @Published var ask = false
    let editing = SearchPDFModel()
    let revision = UUID()
}
struct SearchPreviewFixture: View {
    @ObservedObject var state: SearchPreviewFixtureState
    let hit: LibraryHit
    var body: some View {
        SearchPreviewSplit(askPresented: state.ask, label: "synthetic live search Ask", assistant: { Text("Ask").frame(maxWidth: .infinity, maxHeight: .infinity) }, preview: {
            SearchPDFPreview(hit: hit, query: "evidence", revision: state.revision, open: { _ in }, editing: state.editing)
        })
    }
}
NSApplication.shared.setActivationPolicy(.prohibited)
Task { @MainActor in
    do {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("\\documentclass{article}\n\\begin{document}\n\\cite{k\n\\end{document}".utf8).write(to: root.appendingPathComponent("main.tex"))
        let existing = "@article{known, title={Existing evidence}, author={Earlier, K.}, year={2025}, journal={Computational Methods}, abstract={Spectral {Galerkin} advection and stability}}\n"
        try Data(existing.utf8).write(to: root.appendingPathComponent("existing.bib"))
        let repository = ReferenceRepository(root: root.appendingPathComponent("catalogue"))
        let record = try repository.add([ReferenceRecord(key: "keyExample", fields: ["title": "A synthetic source", "author": "Key, Example", "year": "2026", "abstract": "Wall stress and turbulence closure learning."])])[0]
        let context = root.path
        ReferenceCitationPreferences.write(.init(library: record.library, bibliography: "existing.bib"), context: context)
        defer { UserDefaults.standard.removeObject(forKey: ReferenceCitationPreferences.key(context)) }
        let project = try TeXProject(root, historyEnabled: false)
        let session = ReferenceCitationSession(context: context, repository: repository)
        let controller = MarkdownEditorController(), scroll = controller.makeView()
        controller.texTheme = .remile
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = scroll
        controller.changed = { project.updateBuffer("main.tex", to: $0) }
        controller.update(project.buffers["main.tex"]!, size: 17, serif: false, document: "main.tex")
        let view = controller.textView!, caret = (view.string as NSString).range(of: "\\cite{k").location + 7
        view.setSelectedRange(NSRange(location: caret, length: 0)); window.makeFirstResponder(view)
        guard let completion = await session.completion(source: view.string, selection: view.selectedRange(), buffers: project.buffers) else { fatalError("No citation completion") }
        guard let libraryIndex = completion.items.firstIndex(where: { $0.referenceID == record.id }) else { fatalError("Chosen library is unreachable") }
        precondition(completion.items.first?.label == "Existing evidence", "Citation rows show the paper title")
        precondition(completion.items.first?.citation?.key == "known", "Selected citation discloses its key")
        precondition(completion.items.first?.citation?.metadata.contains("2025") == true &&
                     completion.items.first?.citation?.metadata.contains("Earlier") == true, "Authors and year appear on the row")
        precondition(completion.items.first?.citation?.source == "Computational Methods · Project", "Selected citation shows its publication and origin")
        precondition(completion.items.first?.citation?.appends == false, "The first citation does not show the add symbol")
        precondition(completion.items.first?.referenceID == nil, "Existing project bibliography is suggested first")
        for (query, key) in [("galerkin", "known"), ("synthetic source", record.citationKey), ("closure learning", record.citationKey), ("synthetic turbulence", record.citationKey)] {
            let source = "\\cite{" + query
            let result = await session.completion(source: source, selection: NSRange(location: source.utf16.count, length: 0), buffers: project.buffers)
            precondition(result?.items.contains { $0.citation?.key == key && $0.insertion == key + "}" } == true, "Project/library title and abstract queries insert only a citation key")
        }
        for _ in 0..<12 { _ = await session.completion(source: view.string, selection: view.selectedRange(), buffers: project.buffers) }
        precondition(session.libraryLoads == 1 && session.bibliographyPreparations == 1, "Typing reuses prepared catalogue and bibliography")
        let panel = EditorCompletionPanel()
        let undo = view.undoManager!
        undo.groupsByEvent = false
        panel.show(in: view, tex: true, custom: completion, prepare: { try session.prepare($0, project: project) }, failure: { fatalError($0) })
        precondition(panel.visible, "Native completion panel appears")
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125)!
        for _ in 0..<libraryIndex { precondition(panel.key(down)) }
        undo.beginUndoGrouping()
        precondition(panel.key(event), "Return accepts completion")
        undo.endUndoGrouping()
        precondition(view.string.contains("\\cite{" + record.citationKey + "}"), "Accepted key is inserted with one closing brace")
        precondition(project.buffers["existing.bib"]!.hasPrefix(existing), "Existing bibliography remains byte-for-byte intact")
        let entries = try ReferenceBibTeX.parse(project.buffers["existing.bib"]!)
        precondition(entries.contains { $0.citationKey == record.citationKey }, "Library reference reaches existing bibliography")
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("remile-references.bib").path), "No second bibliography")
        let closedCitation = view.string
        let nextSlot = view.selectedRange()
        precondition((closedCitation as NSString).character(at: nextSlot.location) == 125, "Selecting a key keeps the caret inside the citation")
        let next = await session.completion(source: closedCitation, selection: nextSlot, buffers: project.buffers, appending: true)
        precondition(next?.items.map(\.label) == ["Existing evidence"] && next?.items.first?.citation?.appends == true,
                     "Continuation shows an add symbol and only uncited titles")
        precondition(next?.items.first?.insertion == ", known}", "Continuation inserts a comma independently of the visible title")
        let typedComma = "\\cite{" + record.citationKey + ", k}"
        let manual = await session.completion(source: typedComma, selection: NSRange(location: typedComma.utf16.count - 1, length: 0), buffers: project.buffers)
        precondition(manual?.items.first?.citation?.appends == true && manual?.items.first?.insertion == "known}",
                     "Typing the comma manually still shows the add symbol and does not insert a second comma")
        panel.show(in: view, tex: true, custom: next, prepare: { try session.prepare($0, project: project) })
        undo.beginUndoGrouping()
        precondition(panel.key(event), "Return appends the next citation")
        undo.endUndoGrouping()
        precondition(view.string.contains("\\cite{" + record.citationKey + ", known}"), "A second key adds a single comma and preserves the closing brace")
        undo.undo()
        precondition(view.string == closedCitation, "Undo removes only the second citation and its separator")
        undo.undo()
        undo.groupsByEvent = true
        precondition(view.string.contains("\\cite{k\n"), "Undo restores typed prefix")
        precondition(project.buffers["existing.bib"]!.contains(record.citationKey), "Undo never deletes bibliography entries")
        precondition(!panel.visible, "Completion panel dismisses")
        let beforeRefresh = session.bibliographyPreparations
        _ = await session.completion(source: "\\cite{k", selection: NSRange(location: 7, length: 0), buffers: project.buffers)
        precondition(session.bibliographyPreparations == beforeRefresh && session.libraryLoads == 1, "Continuation already refreshed the changed bibliography and reuses its index")
        session.release()
        weak var releasedSession: ReferenceCitationSession?
        var temporary: ReferenceCitationSession? = ReferenceCitationSession(context: context, repository: repository)
        releasedSession = temporary
        _ = await temporary?.completion(source: "\\cite{k", selection: NSRange(location: 7, length: 0), buffers: project.buffers)
        temporary = nil
        precondition(releasedSession == nil, "Completed citation tasks do not retain the session")
        let pdfBytes = NSMutableData()
        var pageBox = CGRect(x: 0, y: 0, width: 400, height: 500)
        let pdfContext = CGContext(consumer: CGDataConsumer(data: pdfBytes)!, mediaBox: &pageBox, nil)!
        pdfContext.beginPDFPage(nil); pdfContext.textPosition = CGPoint(x: 40, y: 420)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Synthetic source evidence.", attributes: [.font: NSFont.systemFont(ofSize: 14)])), pdfContext)
        pdfContext.endPDFPage()
        pdfContext.beginPDFPage(nil); pdfContext.textPosition = CGPoint(x: 40, y: 420)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Second synthetic page.", attributes: [.font: NSFont.systemFont(ofSize: 14)])), pdfContext)
        pdfContext.endPDFPage(); pdfContext.closePDF()
        let pdfURL = root.appendingPathComponent("source.pdf")
        try (pdfBytes as Data).write(to: pdfURL)
        let evidenceRecord = try repository.importFiles([pdfURL])[0], attachment = evidenceRecord.attachments[0]
        let testPDF = PDFDocument(data: pdfBytes as Data)!
        let reader = ReferencePDFReader()
        var hosting: NSHostingView<ReferencePDFPreview>? = NSHostingView(rootView: ReferencePDFPreview(data: testPDF.dataRepresentation()!, reader: reader, source: attachment))
        window.contentView = hosting; hosting?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        precondition(reader.view?.document != nil, "Source preview loads its PDF")
        var sourcePage = reader.view!.document!.page(at: 0)
        let quoteRange = (sourcePage!.string! as NSString).range(of: "Synthetic source evidence.")
        precondition(quoteRange.location != NSNotFound, "Synthetic PDF has selectable text")
        reader.view?.setCurrentSelection(sourcePage!.selection(for: quoteRange), animate: false)
        // The fixture must release its page before checking the document's lifetime.
        sourcePage = nil
        let selection = try reader.selection()
        precondition(selection.page == 1 && selection.range == quoteRange, "PDF selection supplies its exact page and range")
        let passage = try ReferencePassages.save(recordID: evidenceRecord.id, attachmentID: attachment.id, expectedSHA256: attachment.sha256, page: selection.page, range: selection.range, repository: repository)
        reader.view?.clearSelection(); reader.reveal(passage)
        precondition(reader.view?.currentSelection?.string == passage.text, "Saved evidence returns to and highlights the source text")
        var unrelated = passage; unrelated.id = UUID()
        let otherAttachment = ReferenceAttachment(id: UUID(), name: attachment.name, sha256: attachment.sha256, bytes: attachment.bytes)
        reader.source = otherAttachment; reader.view?.clearSelection(); reader.reveal(unrelated)
        precondition(reader.view?.currentSelection == nil, "Evidence never highlights a different attachment")
        reader.source = attachment
        let detachedPreview = reader.view!
        reader.reveal(passage)
        detachedPreview.highlightedSelections = [detachedPreview.currentSelection!]
        window.contentView = NSView(); hosting = nil
        for _ in 0..<20 where detachedPreview.document != nil { try await Task.sleep(for: .milliseconds(25)) }
        // PDFKit can retain the detached document internally after the native view has released it.
        precondition(detachedPreview.window == nil && detachedPreview.document == nil, "Closing the source preview clears its PDF")
        precondition(detachedPreview.currentSelection == nil && (detachedPreview.highlightedSelections ?? []).isEmpty,
                     "Closing the source preview clears its selections")
        let positionReader = ReferencePDFReader(), paperID = UUID()
        var positionHost: NSHostingView<ReferencePDFPreview>? = NSHostingView(rootView: ReferencePDFPreview(data: pdfBytes as Data, reader: positionReader, positionID: paperID))
        window.contentView = positionHost; positionHost?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        positionReader.go(2)
        precondition(positionReader.page == 2, "The preview can move to the second page")
        window.contentView = NSView(); positionHost = nil
        for _ in 0..<20 where positionReader.savedPage != 2 { try await Task.sleep(for: .milliseconds(25)) }
        precondition(positionReader.savedPage == 2, "Unmounting saves the selected paper's current page")
        positionHost = NSHostingView(rootView: ReferencePDFPreview(data: pdfBytes as Data, reader: positionReader, positionID: paperID))
        window.contentView = positionHost; positionHost?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        precondition(positionReader.page == 2, "Remounting the same paper restores its page")
        window.contentView = NSView(); positionHost = nil
        try await Task.sleep(for: .milliseconds(100))
        positionHost = NSHostingView(rootView: ReferencePDFPreview(data: pdfBytes as Data, reader: positionReader, positionID: UUID()))
        window.contentView = positionHost; positionHost?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        precondition(positionReader.page == 1, "A different paper starts at its first page")
        window.contentView = NSView(); positionHost = nil
        let searchState = SearchPreviewFixtureState()
        let searchHit = LibraryHit(path: pdfURL.path, folderID: UUID().uuidString, page: 1, excerpt: "Synthetic source evidence.", score: 1)
        var searchHost: NSHostingView<SearchPreviewFixture>? = NSHostingView(rootView: SearchPreviewFixture(state: searchState, hit: searchHit))
        window.setContentSize(CGSize(width: 1000, height: 700)); window.contentView = searchHost
        searchHost?.layoutSubtreeIfNeeded()
        for _ in 0..<100 where searchState.editing.document == nil { try await Task.sleep(for: .milliseconds(25)) }
        weak var searchDocument = searchState.editing.document
        precondition(searchDocument?.page(at: 0)?.string?.contains("Synthetic source evidence.") == true, "Actual Search preview loads searchable PDF content")
        for ask in [true, false, true, false] {
            searchState.ask = ask
            try await Task.sleep(for: .milliseconds(200))
            precondition(searchDocument != nil && searchState.editing.document === searchDocument && !searchState.editing.loading, "Ask preserves the actual Search PDF model and loaded document")
        }
        window.contentView = NSView(); searchHost = nil
        for _ in 0..<20 where searchState.editing.document != nil { try await Task.sleep(for: .milliseconds(25)) }
        precondition(searchState.editing.document == nil, "Leaving Search still releases its PDF")
        window.close()
        project.updateBuffer("main.tex", to: "\\documentclass{article}\n\\begin{document}Synthetic closing check.\\end{document}\n")
        precondition(project.save(), "Synthetic project saves before closing")
        let activeBefore = TeXCache.activeCount
        project.compile()
        for _ in 0..<600 where project.compiling { try await Task.sleep(for: .milliseconds(50)) }
        precondition(!project.compiling && project.pdf != nil, "Closing check has a compiled preview")
        let home = HomeModel(); home.texProject = project
        precondition(home.closeTeX(), "Saved project closes")
        precondition(project.pdf == nil && TeXCache.activeCount == activeBefore, "Closing releases preview and build even while the model is retained")
        project.stop()
        print("Passed native citation popup, acceptance, bibliography preservation, Undo, cache reuse and PDF/session lifetime checks")
        exit(0)
    } catch { print("Citation verification failed:", error); exit(1) }
}
NSApplication.shared.run()

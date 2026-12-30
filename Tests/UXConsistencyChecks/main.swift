import AppKit
import SwiftUI
import PDFKit

@_cdecl("__isPlatformVersionAtLeast")
public func hostVersionAtLeast(_ major: Int32, _ minor: Int32, _ patch: Int32) -> Int32 {
    ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: Int(major), minorVersion: Int(minor), patchVersion: Int(patch))) ? 1 : 0
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
var checks = 0
func check(_ value: Bool, _ name: String) { precondition(value, name); checks += 1; print("PASS: " + name); fflush(stdout) }
@MainActor func render<V: View>(_ view: V, name: String, size: CGSize, dark: Bool, checksRuler: Bool = false) async throws {
    let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let controller = NSHostingController(rootView: view.font(RemileType.control).buttonStyle(RemileActionStyle()).environment(\.colorScheme, dark ? .dark : .light).foregroundStyle(RemileStyle.ink).tint(RemileStyle.accent))
    controller.sizingOptions = []
    let host = controller.view
    window.contentViewController = controller; window.setContentSize(size); host.frame = .init(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    // A bounded run-loop turn lets AppKit realise controls without driving input or network requests.
    try await Task.sleep(for: .milliseconds(120))
    host.layoutSubtreeIfNeeded()
    let measured = controller.sizeThatFits(in: size)
    if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if checksRuler { checkTeXBoundaries(in: host, bitmap: bitmap, name: name) }
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + ".png"))
    }
    print("SIZE: \(name) \(measured) within \(size)"); fflush(stdout)
    check(measured.width <= size.width + 1, name + " fits horizontally")
    check(measured.height <= size.height + 1, name + " fits vertically")
    window.orderOut(nil)
}
@MainActor private func checkTeXBoundaries(in host: NSView, bitmap: NSBitmapImageRep, name: String) {
    func findView<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
        if let matching = view as? View { return matching }
        return view.subviews.lazy.compactMap { findView(type, in: $0) }.first
    }

    guard let ruler = findView(EditorLineRuler.self, in: host), let source = ruler.scrollView,
          let preview = findView(TeXPreviewPDFView.self, in: host) else {
        preconditionFailure("Missing source or PDF preview in " + name)
    }
    let sourceEdge = source.convert(source.bounds, to: host).maxX
    let previewEdge = preview.convert(preview.bounds, to: host).minX
    check(abs(previewEdge - sourceEdge) < 0.5, name + " source and native PDF meet without a gutter")

    let frame = ruler.convert(ruler.bounds, to: host)
    let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
    let top = host.isFlipped ? frame.minY : host.bounds.height - frame.maxY
    let x = Int((frame.maxX * scale).rounded())
    let y = Int(((top - 12) * scale).rounded())
    let color = bitmap.colorAt(x: x - 5, y: y)
    check(color != nil && ((x - 4)...(x + 4)).allSatisfy { bitmap.colorAt(x: $0, y: y) == color },
          name + " line-number gutter stops at the source toolbar")
}
Task { @MainActor in
    do {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let original = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var preferences = original; preferences[NetworkAccessGate.preference] = true; preferences["assistant.provider"] = "Off"
        preferences[AnimationPolicy.preference] = false
        preferences["latex.lineNumbers"] = true
        preferences["latex.theme"] = TeXEditorTheme.remile.rawValue
        preferences[RemarkableExtensionAccess.enabledKey] = false
        preferences[CopilotExtension.activationPreference] = false
        UserDefaults.standard.setVolatileDomain(preferences, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        let library = OverleafLibrary(directory: output.appendingPathComponent("fixture-library"))
        let free = library.saveAccount(name: "A long account name for layout checks", token: "", plan: .free)!
        let premium = library.saveAccount(name: "Research", token: "", plan: .premium)!
        let home = HomeModel(index: LibraryIndex(location: output.appendingPathComponent("search.sqlite")), overleaf: library)
        let references = ReferenceModel(repository: ReferenceRepository(root: output.appendingPathComponent("references")))
        let readOnlyReferences = ReferenceModel(repository: ReferenceRepository(root: output.appendingPathComponent("references"), readOnly: true))
        let projectRoot = output.appendingPathComponent("tex-project")
        try TeXProjectCreation.create(at: projectRoot)
        let project = try TeXProject(projectRoot, historyEnabled: false)
        let connected = try TeXProject(projectRoot, historyEnabled: false)
        let connection = OverleafConnection(id: UUID(), projectID: String(repeating: "a", count: 24),
                                            name: "Synthetic manuscript", account: "Research", branch: "main")
        let pdf = PDFDocument(); let page = PDFPage(image: NSImage(size: NSSize(width: 400, height: 550), flipped: false) { rect in NSColor.white.setFill(); rect.fill(); return true })!
        pdf.insert(page, at: 0); let data = pdf.dataRepresentation()!
        connected.pdf = pdf
        project.pdf = pdf
        let markdown = "# A calm workspace\n\nText stays readable while the controls keep their own scale."
        let populatedReferences = ReferenceModel(repository: ReferenceRepository(root: output.appendingPathComponent(UUID().uuidString)))
        let paper = ReferenceRecord(type: "article", fields: [
            "title": "A validation framework for turbulent combustion models",
            "author": "Chen, Alex and Rivera, Sam",
            "journal": "Journal of Applied Modelling",
            "year": "2026"
        ])
        let saved = await withCheckedContinuation { continuation in
            populatedReferences.save(paper, existing: false, onFailure: { continuation.resume(returning: false) },
                                     onSaved: { continuation.resume(returning: true) })
        }
        check(saved && populatedReferences.selection?.title == paper.title, "Reference fixture opens a selected paper")
        for dark in [false, true] {
            let theme = dark ? "dark" : "light"
            check(RemileArtwork.image("harbour-focus", dark: dark) != nil, "Harbour artwork loads in " + theme)
            for width in [CGFloat(640), CGFloat(1200)] {
                let size = CGSize(width: width, height: 700), suffix = "-\(Int(width))-" + theme
                try await render(HomeWorkspace(model: home, loadOnAppear: false), name: "home" + suffix, size: size, dark: dark)
                try await render(LibrarySearchView(model: home, open: { _ in }, goHome: {}), name: "search" + suffix, size: size, dark: dark)
                try await render(MarkdownWorkspace(source: .constant(markdown), mode: .split), name: "markdown" + suffix, size: size, dark: dark)
                try await render(TeXWorkspace(project: project, close: {}), name: "latex" + suffix, size: size, dark: dark)
                project.compiling = true
                try await render(TeXWorkspace(project: project, close: {}), name: "latex-compiling" + suffix, size: size, dark: dark)
                project.compiling = false
                try await render(PDFWorkspace(data: data, updateDocument: { _ in }), name: "pdf" + suffix, size: size, dark: dark)
                try await render(ReferenceWorkspace(model: references, goHome: {}), name: "reference" + suffix, size: size, dark: dark)
                try await render(ReferenceWorkspace(model: readOnlyReferences, goHome: {}), name: "reference-read-only" + suffix, size: size, dark: dark)
                try await render(ExtensionsWorkspace(references: references, showReference: {}), name: "extensions" + suffix, size: size, dark: dark)
                try await render(WriterWorkspace(model: WriterModel(), goHome: {}), name: "writer" + suffix, size: size, dark: dark)
                let overleafImport = OverleafProjects(library: library, open: { _ in }, prepareRemoval: { _ in true })
                    .environment(\.remileDialogViewport, size)
                try await render(overleafImport, name: "overleaf" + suffix, size: size, dark: dark)
            }
            let wide = CGSize(width: 1920, height: 900)
            try await render(TeXWorkspace(project: project, close: {}), name: "latex-editor-1920-" + theme, size: wide, dark: dark, checksRuler: true)
            try await render(WriterWorkspace(model: WriterModel(), goHome: {}), name: "writer-1920-" + theme, size: wide, dark: dark)
            try await render(TeXWorkspace(project: connected, close: {}, title: "Overleaf", overleafConnection: connection),
                             name: "overleaf-editor-1920-" + theme, size: wide, dark: dark, checksRuler: true)
            var copilot = preferences
            copilot[CopilotExtension.activationPreference] = true
            copilot[CopilotExtension.preference] = false
            UserDefaults.standard.setVolatileDomain(copilot, forName: UserDefaults.argumentDomain)
            try await render(TeXWorkspace(project: connected, close: {}, title: "Overleaf", overleafConnection: connection),
                             name: "overleaf-editor-copilot-1920-" + theme, size: wide, dark: dark, checksRuler: true)
            try await render(MarkdownWorkspace(source: .constant(markdown), mode: .split),
                             name: "markdown-copilot-1920-" + theme, size: wide, dark: dark)
            UserDefaults.standard.setVolatileDomain(preferences, forName: UserDefaults.argumentDomain)
            try await render(CopilotConnectionView(), name: "copilot-setup-" + theme,
                             size: CGSize(width: 580, height: 340), dark: dark)
            if dark {
                var paper = preferences
                paper["latex.theme"] = TeXEditorTheme.paper.rawValue
                UserDefaults.standard.setVolatileDomain(paper, forName: UserDefaults.argumentDomain)
                try await render(TeXWorkspace(project: connected, close: {}, title: "Overleaf", overleafConnection: connection),
                                 name: "overleaf-editor-paper-1920-dark", size: wide, dark: dark, checksRuler: true)
                UserDefaults.standard.setVolatileDomain(preferences, forName: UserDefaults.argumentDomain)
            }
            let panelSize = CGSize(width: 720, height: 540)
            try await render(TeXHistoryPanel(project: project), name: "latex-history-" + theme, size: panelSize, dark: dark)
            try await render(TeXLogPanel(project: project), name: "latex-log-" + theme, size: panelSize, dark: dark)
            let writingTools = TeXWorkspace(project: project, close: {})
                .remileModal(presented: true) { viewport in
                    EditorToolsPanel(project: project, tool: .unusedAcronyms, availableSize: viewport, dismiss: {})
                }
            try await render(writingTools, name: "latex-tools-" + theme, size: panelSize, dark: dark)
            try await render(EditorFindBar(state: EditorFindState()), name: "editor-find-" + theme, size: CGSize(width: 740, height: 40), dark: dark)
            try await render(LibrarySearchView(model: home, open: { _ in }), name: "search-1920-" + theme, size: wide, dark: dark)
            home.askPresented = true
            try await render(LibrarySearchView(model: home, open: { _ in }), name: "search-ask-1200-" + theme,
                             size: CGSize(width: 1200, height: 700), dark: dark)
            try await render(LibrarySearchView(model: home, open: { _ in }), name: "search-ask-560-" + theme,
                             size: CGSize(width: 560, height: 700), dark: dark)
            home.askPresented = false
            try await render(ReferenceWorkspace(model: populatedReferences, goHome: nil), name: "reference-populated-1920-" + theme, size: wide, dark: dark)
            try await render(OverleafAccountManager(library: library, selected: free.id, prepareRemoval: { _ in true }, close: {}), name: "account-free-" + theme, size: CGSize(width: 680, height: 500), dark: dark)
            try await render(OverleafAccountManager(library: library, selected: premium.id, requestGitToken: true, prepareRemoval: { _ in true }, close: {}), name: "account-git-" + theme, size: CGSize(width: 680, height: 500), dark: dark)
            try await render(ReaderSettings(), name: "settings-" + theme, size: CGSize(width: 720, height: 560), dark: dark)
            var dictionary = preferences
            dictionary[EditorDictionary.preference] = "flamelet\nLES\nsubfilter"
            UserDefaults.standard.setVolatileDomain(dictionary, forName: UserDefaults.argumentDomain)
            try await render(EditorDictionarySettings(), name: "personal-dictionary-" + theme,
                             size: CGSize(width: 440, height: 375), dark: dark)
            UserDefaults.standard.setVolatileDomain(preferences, forName: UserDefaults.argumentDomain)
            try await render(StorageSetup(iCloud: output), name: "icloud-setup-" + theme, size: CGSize(width: 472, height: 180), dark: dark)
            try await render(ReaderSettings(initialPage: .markdown), name: "markdown-settings-" + theme,
                             size: CGSize(width: 760, height: 600), dark: dark)
            try await render(PDFSettingsForm(), name: "pdf-settings-" + theme, size: CGSize(width: 550, height: 480), dark: dark)
        }
        print("Passed \(checks) cross-workspace layout checks")
        exit(0)
    } catch { print("FAILED: \(error)"); exit(1) }
}
app.run()

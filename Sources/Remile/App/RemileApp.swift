import SwiftUI
import AppKit

@MainActor
final class RemileDelegate: NSObject, NSApplicationDelegate {
    private var automationTask: Task<Void, Never>?
    private var quitSync: Task<Void, Never>?
    private var quitDeadline: Task<Void, Never>?
    func bind() {
        guard automationTask == nil else { return }
        EditorDictionaryStore.shared.start()
        Task.detached(priority: .utility) { RetiredPublisherSession.clear(); TeXCache.prune() }
        Task.detached(priority: .utility) {
            if StoragePaths.warmConfiguredStorage() {
                await MainActor.run { NotificationCenter.default.post(name: StoragePaths.changed, object: nil) }
            }
        }
        automationTask = Task { @MainActor in
            await EditorBridge.serve({ RemileWindows.shared.active }, showHome: { RemileWindows.shared.requestHome() })
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        automationTask?.cancel()
        AssistantHistory.finishPendingOperations()
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard quitSync == nil else { return .terminateLater }
        sender.keyWindow?.makeFirstResponder(nil)
        let homes = RemileWindows.shared.models
        for home in homes {
            let window = RemileWindows.shared.window(for: home)
            if !home.libraryReader.confirmLeaving(in: window) || !home.reader.confirmLeaving(in: window) ||
                !home.shelter.reader.confirmLeaving(in: window) || home.writer?.confirmLeaving(in: window) == false ||
                !home.pdfSearchEditing.confirmLeaving(in: window) ||
                home.texProject?.confirmLeaving(in: window, prepareOnly: true) == false { return .terminateCancel }
        }
        for home in homes { home.texProject?.finishLeaving() }
        let workspaces = homes.flatMap { [$0.overleafProject, $0.overleaf.warmProject].compactMap { $0?.liveWorkspace } }
            .filter { $0.hasUnconfirmedEdits }
        guard !workspaces.isEmpty else { return .terminateNow }
        quitSync = Task {
            await withTaskGroup(of: Void.self) { group in
                for workspace in workspaces { group.addTask { await workspace.finishPendingEdits() } }
            }
            guard !Task.isCancelled else { return }
            quitDeadline?.cancel()
            quitSync = nil
            sender.reply(toApplicationShouldTerminate: true)
        }
        quitDeadline = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            quitSync?.cancel()
            quitSync = nil
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { RemileWindows.shared.openExternalDocument(url) }
    }
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(title: "New Window", action: #selector(newWindow), keyEquivalent: "")
        item.target = self; menu.addItem(item)
        return menu
    }
    @objc private func newWindow() { RemileWindows.shared.createWindow?(); NSApp.activate(ignoringOtherApps: true) }
}

@main
struct RemileEntry {
    @MainActor private static var storageUpdated = false

    @MainActor static func takeStorageUpdate() -> Bool {
        defer { storageUpdated = false }
        return storageUpdated
    }

    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--cli" {
            let arguments = Array(CommandLine.arguments.dropFirst(2))
            Task { @MainActor in exit(await EditorCLI.run(arguments)) }
            dispatchMain()
        }
        UserDefaults.standard.removeObject(forKey: NetworkAccessGate.preference)
        if AppInstallation.runIfNeeded() { return }
        do { try LegacyMigration.run() }
        catch { let alert = NSAlert(); alert.messageText = "Could not migrate your library"; alert.informativeText = error.localizedDescription + " Your previous data is unchanged."; alert.runModal(); return }
        if UserDefaults.standard.data(forKey: StoragePaths.pendingFolder)?.isEmpty == false ||
            UserDefaults.standard.string(forKey: StorageLocation.pendingPreference) != nil {
            try? StoragePaths.restoreLocalSearch(to: StorageLocation.search)
        }
        if let change = UserDefaults.standard.data(forKey: StoragePaths.pendingFolder), !change.isEmpty {
            applyStorageChange("remile", keys: [StoragePaths.pendingFolder]) {
                try StoragePaths.applyPendingFolder()
                storageUpdated = true
            }
        }
        applyStorageChange("Storage", keys: [StorageLocation.pendingPreference]) { try StoragePaths.applyPendingStorage() }
        applyStorageChange("Reference", keys: [StoragePaths.pendingReferencePreference, StoragePaths.pendingReferenceOpen]) { try StoragePaths.applyPendingReference() }
        OverleafLibrary.clearAbandonedManualReviews()
        RemileScrollbars.install()
        RemileContextMenus.shared.install()
        RemileApp.main()
    }
    @MainActor private static func applyStorageChange(_ label: String, keys: [String], _ apply: () throws -> Void) {
        do { try apply() }
        catch {
            let alert = NSAlert(); alert.messageText = "Could not change the " + label + " folder"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "Keep Current Folder"); alert.addButton(withTitle: "Try Next Launch")
            if alert.runModal() == .alertFirstButtonReturn { keys.forEach(UserDefaults.standard.removeObject(forKey:)) }
        }
    }
}

private struct ExternalDocumentWindow: Codable, Hashable {
    let url: URL
    let id: UUID

    init(url: URL) { self.url = url; id = UUID() }
}

struct RemileApp: App {
    @NSApplicationDelegateAdaptor(RemileDelegate.self) private var delegate
    var body: some Scene {
        WindowGroup("remile.", id: "home") { RemileWindow(delegate: delegate) }
            .defaultSize(width: 1120, height: 800)
            .commands { RemileCommands(); WorkspaceCommands() }
        WindowGroup("remile.", id: "document", for: ExternalDocumentWindow.self) { $document in
            RemileWindow(delegate: delegate, externalDocument: document?.url)
        }
        .defaultSize(width: 1120, height: 800)
        .commands { RemileCommands(); WorkspaceCommands() }
        Settings { ReaderSettings().modifier(ReaderAppearanceModifier()).modifier(NetworkAccessScope()) }
    }
}

private struct RemileWindow: View {
    let delegate: RemileDelegate
    @StateObject private var home: HomeModel
    @Environment(\.openWindow) private var openWindow
    @RemileMotionDisabled private var reduceMotion
    @State private var showsStorageUpdate = false

    init(delegate: RemileDelegate, externalDocument: URL? = nil) {
        self.delegate = delegate
        _home = StateObject(wrappedValue: RemileWindows.shared.makeHome(externalDocument: externalDocument))
    }

    var body: some View {
        ReadingShell(home: home, reader: home.reader).modifier(ReaderAppearanceModifier()).modifier(NetworkAccessScope())
            .onAppear {
                RemileWindows.shared.bindOpeningWindows(
                    home: { openWindow(id: "home") },
                    document: { openWindow(id: "document", value: ExternalDocumentWindow(url: $0)) }
                )
                delegate.bind()
            }
            .overlay(alignment: .top) {
                if showsStorageUpdate {
                    SymbolLabel("Storage location updated", systemImage: "checkmark.circle")
                        .font(RemileType.control)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: RemileRadius.card))
                        .padding(.top, 12)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .task {
                guard RemileEntry.takeStorageUpdate() else { return }
                let animation = !reduceMotion ? RemileMotion.panel : nil
                withAnimation(animation) { showsStorageUpdate = true }
                try? await Task.sleep(for: .seconds(3))
                withAnimation(animation) { showsStorageUpdate = false }
            }
    }
}

private struct RemileCommands: Commands {
    @ObservedObject private var windows = RemileWindows.shared
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates") { Task { await RemileUpdates.shared.check(showResult: true) } }
        }
        if let model = windows.active { HomeCommands(model: model) }
        else {
            CommandGroup(replacing: .newItem) {
                Button("New Window") { windows.createWindow?() }.keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button("New Markdown") { windows.perform { $0.newMarkdown() } }.keyboardShortcut("n")
                Button("Open…") { windows.perform { if let url = $0.chooseDocument() { windows.openExternalDocument(url) } } }.keyboardShortcut("o")
            }
        }
    }
}

private struct HomeCommands: Commands {
    @FocusedValue(\.newShelterNote) private var newShelterNote
    @ObservedObject var model: HomeModel
    @ObservedObject private var overleaf: OverleafLibrary
    @ObservedObject private var reader: ReadingSession
    @ObservedObject private var libraryReader: ReadingSession
    @ObservedObject private var shelterReader: ReadingSession

    init(model: HomeModel) {
        self.model = model
        overleaf = model.overleaf
        reader = model.reader
        shelterReader = model.shelter.reader
        libraryReader = model.libraryReader
    }

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("remile. User Guide") { model.guidePresented = true }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Window") { RemileWindows.shared.createWindow?() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Writer") { model.newWriter() }
            Button("New Markdown") { model.newMarkdown() }
                .keyboardShortcut(model.showsShelter ? nil : KeyboardShortcut("n"))
            if model.showsShelter {
                Button("New Note") { newShelterNote?() }.keyboardShortcut("n").disabled(newShelterNote == nil)
            }
            Button("Open LaTeX Project…") { model.chooseTeX() }
            Divider()
            Button("Open…") { if let url = model.chooseDocument() { RemileWindows.shared.openExternalDocument(url) } }.keyboardShortcut("o")
        }
        CommandGroup(after: .importExport) {
            Button("Convert to PDF…") { model.presentConversion() }
            Button("Compress PDF…") { model.presentCompression(!model.foregroundReader.dirty && model.foregroundReader.url?.pathExtension.lowercased() == "pdf" ? model.foregroundReader.url : nil) }
            Button("Combine PDFs…") { model.create(.combine, open: model.open) }
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…") {
                if model.showsEditor, let writer = model.writer { writer.printDocument() }
                else { NotificationCenter.default.post(name: Notification.Name("remile.print"), object: model.foregroundReader) }
            }.keyboardShortcut("p").disabled(!hasReadableDocument)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") {
                if model.showsEditor, let writer = model.writer { writer.save() }
                else if model.showsEditor, let project = model.texProject { project.save() }
                else { model.foregroundReader.save() }
            }.keyboardShortcut("s").disabled(!model.showsEditor && !model.showsLibraryDocument && !(model.showsShelter && shelterReader.url != nil))
            Button(model.showsEditor && model.writer != nil ? "Save As…" : "Save a Copy…") {
                if model.showsEditor, let writer = model.writer { writer.saveAs() }
                else { model.foregroundReader.saveCopy() }
            }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!hasReadableDocument)
        }
        CommandGroup(after: .saveItem) {
            Button(model.showsEditor && model.texProject != nil ? "Close Tab" : "Close Document") {
                if model.showsLibraryDocument { model.closeLibraryDocument() }
                else if model.closesWithDocument, model.showsEditor {
                    if model.texProject?.closeSelectedFileTab() != true { NSApp.keyWindow?.performClose(nil) }
                }
                else if model.showsEditor, model.writer != nil { model.closeWriter() }
                else if model.showsEditor, let project = model.texProject {
                    if !project.closeSelectedFileTab() { model.closeTeXEditor() }
                }
                else if model.showsEditor, model.reader.url != nil { model.reader.close() }
                else { NSApp.keyWindow?.performClose(nil) }
            }.keyboardShortcut("w")
        }
        CommandGroup(after: .textEditing) {
            Button("Toggle Comment") { NotificationCenter.default.post(name: Notification.Name("remile.toggleComment"), object: model.texProject) }
                .keyboardShortcut("/").disabled(!model.showsEditor || model.texProject == nil)
        }
    }

    private var hasReadableDocument: Bool {
        model.showsLibraryDocument || (model.showsShelter && shelterReader.url != nil) ||
            (model.showsEditor && (model.writer != nil || model.reader.url != nil))
    }

}
